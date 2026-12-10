import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';
import '../../../design/edges.dart' show HermesBottomScrim;
import '../../../design/tokens.dart' show HermesChrome, HermesType;
import '../../../services/app_lock_sensitive_read_fence.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/attachment_draft.dart';
import '../../../models/hosted_groups.dart';
import '../../../services/attachment_uploader.dart';
import '../../../services/tui_gateway_client.dart'
    show TuiGatewayEvent, TuiGatewayRpcError;
import '../../../services/turn_outbox_store.dart'
    show AttachmentOwnershipCoordinator;
import '../../../theme/app_theme.dart';
import '../../../utils/plain_preview.dart';
import '../../../utils/unread_rules.dart';
import '../../../widgets/anchored_transcript_scroll.dart';
import '../../../widgets/attachment_source_sheet.dart';
import '../../../widgets/chat/chat_notch.dart';
import '../../../widgets/chat/composer_pasted_image.dart';
import '../../../widgets/extent_reporter.dart';
import '../../../widgets/chat/console_composer.dart';
import '../../../widgets/floating_chat_header.dart';
import '../../../widgets/hermes_app_bar.dart';
import '../../../feedback/feedback_policy.dart';
import '../../../widgets/hermes_notice.dart';
import '../../../widgets/chat/mention_chips.dart';
import '../../../theme/motion.dart';
import '../../../widgets/hermes_premium_ui.dart';
import '../../../widgets/mission_profile_avatar.dart';
import '../../data/room_log_cursor.dart';
import 'room_dictation.dart';
import 'room_gateway.dart';
import 'room_header.dart';
import 'room_mention_chips.dart';
import 'room_mentions.dart';
import '../../../models/hosted_group_context.dart' show PausedDiscussion;
import 'room_models.dart';
import 'room_paused_discussions.dart';
import 'room_prefs.dart';
import 'room_sheets.dart';
import 'room_task_recovery_card.dart';
import 'room_team_settings_sheet.dart';
import 'room_thread_drafts.dart';
import 'room_widgets.dart';

/// Composer draft persistence for one room (Mission Control adapts the
/// encrypted `ChatDraftStore`).
abstract interface class RoomDraftStore {
  /// [preparedId] is set while the stored text is a send still waiting for
  /// the server's acknowledgement; [preparedText] is the leading part of the
  /// text that is that send (null: all of it). [files] are the composer's
  /// files, or that send's files while it is bound: their names, sizes,
  /// ids and private-copy paths, never their bytes.
  Future<RoomDraft> load();
  Future<void> save(
    String text, {
    String? threadId,
    String? preparedId,
    String? preparedText,
    List<AttachmentDraft> files = const [],
  });

  /// Retires the send [preparedId]: only its own text, never what was typed
  /// after it.
  Future<void> clear({required String preparedId});

  /// Deletes the private copies of [files] that no stored draft still
  /// names (a message that left the outbox).
  Future<void> retire(List<AttachmentDraft> files);
}

typedef RoomDraft = ({
  String text,
  String? threadId,
  String? preparedId,
  String? preparedText,
  List<AttachmentDraft> files,

  /// Names of stored files whose private copy is gone.
  List<String> missingFiles,
});

/// The room's durable outbox: every message the user sent that the server
/// has not acknowledged, each in its own record, oldest first. The
/// composer's draft is a single slot that the next save replaces, so a
/// queued message and its files never live only there. A draft store that
/// also implements this keeps queued messages across a restart.
abstract interface class RoomOutboxStore {
  /// Resolves once [id] is stored: its text, its thread and the names,
  /// sizes, ids and private-copy paths of [files], never their bytes.
  Future<void> enqueue(
    String id,
    String text, {
    required String threadId,
    List<AttachmentDraft> files = const [],
  });

  Future<List<RoomQueuedSend>> queued();

  /// [id] was acknowledged, or the user took it back.
  Future<void> dequeue(String id);
}

typedef RoomQueuedSend = ({
  String id,
  String text,
  String threadId,
  List<AttachmentDraft> files,
  List<String> missingFiles,
});

/// A stored draft bound to a send: [sent] is that send's own text, the
/// leading part of [text]; whatever follows it was typed later.
/// One transcript item: stable identity, what it is for the unread rules,
/// its log sequence (0 when it has none) and how to build it.
typedef _RoomItem = ({
  String key,
  UnreadRowKind kind,
  int seq,
  Widget Function() build,
});

typedef _HeldDraft = ({
  String text,
  String sent,
  String? threadId,
  String preparedId,
  List<AttachmentDraft> files,
});

/// [pendingAttachmentLimitViolation] with the limits of the room's own
/// store, which the server refuses past (`gateway/hosted_room_attachments.py`
/// `MAX_ATTACHMENT_BYTES`, `MAX_MESSAGE_ATTACHMENT_BYTES`).
PendingAttachmentLimitViolation? roomStoreLimitViolation({
  required int sizeBytes,
  required int currentBatchBytes,
}) {
  if (sizeBytes <= 0) return PendingAttachmentLimitViolation.invalid;
  if (sizeBytes > HostedGroupAttachment.maxBytes) {
    return PendingAttachmentLimitViolation.item;
  }
  if (currentBatchBytes + sizeBytes > HostedGroupAttachment.maxMessageBytes) {
    return PendingAttachmentLimitViolation.batch;
  }
  return null;
}

/// [bytes] as the "too large" wording shows it: the store's limits are
/// decimal megabytes, the Dashboard's binary ones.
String _megabytes(int bytes, {required bool store}) =>
    '${bytes ~/ (store ? 1000000 : 1024 * 1024)} MB';

/// The part of [held] typed after its send, without the separator.
String _typedAfterSend(_HeldDraft held) {
  if (held.text.length <= held.sent.length ||
      !held.text.startsWith(held.sent)) {
    return '';
  }
  final rest = held.text.substring(held.sent.length);
  return rest.startsWith('\n') ? rest.substring(1) : rest;
}

String _joinDraft(String a, String b) => a.trim().isEmpty
    ? b
    : b.trim().isEmpty
    ? a
    : '$a\n$b';

/// Which call failed and how, without any message content: the error type,
/// the RPC method for gateway errors (`groups.state`, `groups.log`,
/// `groups.capabilities`) with its code and failure kind, and the text of
/// local errors only when it is one of the client's own constants below.
/// Any other message may carry remote text and is never logged.
String roomRefreshFailureKind(Object error) {
  if (error is TuiGatewayRpcError) {
    return 'TuiGatewayRpcError method=${error.method} code=${error.code} '
        'kind=${error.failureKind?.name} reason=${error.reason}';
  }
  final message = switch (error) {
    StateError(:final message) => message,
    FormatException(:final message) => message,
    _ => null,
  };
  if (message != null && _roomRefreshLocalFailures.contains(message)) {
    return '${error.runtimeType} $message';
  }
  return error.runtimeType.toString();
}

/// Constant failure texts of the room read path (this screen, Mission
/// Control's repository and the gateway client), safe to log.
const _roomRefreshLocalFailures = {
  'room refresh authority changed',
  'room refresh unavailable',
  'incoherent hosted room mutation readback',
  'hosted group capability unavailable',
  'hosted groups unsupported',
  'MissionControlRepository is closed',
  'Hermes Desktop WebSocket is not connected',
};

/// The hosted Room screen (spec 070 S3): group-chat layout, round panel,
/// approvals/retry/stop, activity, shared composer and attachments.
class RoomScreen extends StatefulWidget {
  final HostedGroupRoom room;
  final HostedGroupLogPage? log;
  final RoomDriverStatus? driverStatus;
  final RoomGateway gateway;
  final RoomCapabilities capabilities;
  final RoomProfileResolver profileFor;
  final MissionProfileAvatarCache? avatarCache;
  final RoomLocalPrefs prefs;
  final RoomDraftStore? drafts;
  final RoomAttachmentUploader? uploader;

  /// The room's own file store, when the server lists
  /// `groups.attachment.upload`. Files then go there, as Hermes Desktop
  /// sends them; [uploader] stays the path for a server without it.
  final RoomFileStore? fileStore;
  final RoomAttachmentActions? attachmentActions;
  final RoomDictation? dictation;

  /// Room title/picture as Desktop shows them (`ui_meta` identity).
  final String? displayName;
  final Widget? roomAvatar;
  final void Function(HostedGroupMember member)? onOpenMember;

  /// Reads and answers prompts open in members' own sessions (clarify,
  /// approvals the room driver does not report). Null: not available.
  final RoomMemberPromptSource? memberPrompts;
  final GatewayRoomMemberCompressor? memberCompressor;

  /// Reads local members' live turn steps while the Activity sheet is
  /// open. Null: not available (rows fall back to the log's state).
  final RoomMemberLiveSource? memberLive;

  /// Opens a member's room session as a chat ([storedSessionId] is its
  /// durable id), where the full request UI is available.
  final void Function(HostedGroupMember member, String storedSessionId)?
  onOpenMemberChat;

  /// Poll timer seam for tests (defaults to [Timer.new]).
  final RoomPollTimerFactory? pollTimer;
  final DateTime Function()? clock;

  /// The connection's global events: `groups.changed` naming this room
  /// reads it at once. Null: the room only polls.
  final Stream<TuiGatewayEvent>? changes;

  /// Whether [changes] is live now (the socket is up and announced change
  /// events). Only then may a room whose `groups.state` says
  /// `change_events` poll as a backstop.
  final bool Function()? pushesLive;

  const RoomScreen({
    super.key,
    required this.room,
    required this.gateway,
    required this.capabilities,
    required this.profileFor,
    required this.prefs,
    this.log,
    this.driverStatus,
    this.avatarCache,
    this.drafts,
    this.uploader,
    this.fileStore,
    this.attachmentActions,
    this.dictation,
    this.displayName,
    this.roomAvatar,
    this.onOpenMember,
    this.memberPrompts,
    this.memberCompressor,
    this.memberLive,
    this.onOpenMemberChat,
    this.pollTimer,
    this.clock,
    this.changes,
    this.pushesLive,
  });

  @override
  State<RoomScreen> createState() => RoomScreenState();
}

class RoomScreenState extends State<RoomScreen> with WidgetsBindingObserver {
  late HostedGroupRoom _room = widget.room;
  late HostedGroupLogPage? _log = widget.log;
  late RoomDriverStatus? _driver = widget.driverStatus;
  late final RoomLogPoller _poller;
  final TextEditingController _composer = TextEditingController();
  final FocusNode _focus = FocusNode();

  /// Focus scope of the transcript. Tapping a message gives focus to its
  /// selection region; when that row later leaves the lazy list (scrolled
  /// away or rebuilt) the framework hands focus back to the scope's
  /// previously focused child. Without a scope of its own that child is the
  /// composer, and the keyboard opens by itself mid-scroll.
  final FocusScopeNode _transcriptFocus = FocusScopeNode(
    debugLabel: 'room-transcript',
  );
  late final AnchoredTranscriptScrollController _transcriptScroll =
      AnchoredTranscriptScrollController(following: () => _reading == null);
  final GlobalKey _transcriptKey = GlobalKey(debugLabel: 'room-transcript');
  bool _openAnchored = false;

  /// Reading anchor. The transcript is two slivers around a center: the
  /// history up to a boundary row (center sliver, growing up) and every
  /// item after it (growing down). While following, the boundary is the
  /// newest history row and only volatile rows (own pending sends, cards,
  /// "is replying") sit below it, so they come and go without moving the
  /// history. While reading ([_reading]) the boundary stays where the
  /// reader left the bottom (or where they landed on the divider): new
  /// content grows below it and what they read never moves. Back at the
  /// bottom everything merges again, pinned by the scroll controller.
  final GlobalKey _centerKey = GlobalKey(debugLabel: 'room-center');

  /// Last history row kept in the center while reading, and the newest log
  /// sequence at that moment: the pill counts only news after it.
  ({String boundary, int ceiling})? _reading;

  /// Unread rules (unread_rules.dart): whether the room is on screen, the
  /// newest sequence when it was hidden, a pending "came back after
  /// leaving", and what was already there when the reader arrived.
  late final UnreadPresence _presence = UnreadPresence(clock: () => _now);
  bool _coverVisible = true;
  int? _awaySeq;
  int? _returnFrom;
  bool _rebasePending = false;
  int? _arrivedThroughSeq;
  bool _landPending = false;
  bool _programmaticScroll = false;

  /// rp1215: owner message just shown from a quote chip, briefly washed.
  String? _highlightedEventId;
  Timer? _highlightTimer;

  /// Context kept above the divider when landing on it.
  static const double _landingContext = 56;
  Set<String> _dismissedTasks = const {};
  bool _localLoaded = false;
  bool _detailOpen = false;

  /// Live steps of working local members, read only while the Activity
  /// sheet is open and the room works.
  Map<String, RoomMemberLive> _live = const {};
  Timer? _liveTimer;
  bool _liveReading = false;

  /// Header shows only the name while the reader is up in the history.
  /// fh1215: what the floating header covers at the top of the screen.
  /// The transcript reserves it above its oldest row and the landing keeps
  /// the divider below it.
  double _headerInset = 0;

  /// Measured height of the floating bottom stack (fade, stale line and
  /// composer). The transcript runs to the bottom under it and reserves
  /// this much below its newest row, so the last message can always
  /// scroll clear of the composer.
  final ValueNotifier<double> _composerExtent = ValueNotifier(0);

  void _setComposerExtent(double value) {
    if ((value - _composerExtent.value).abs() < 0.5) return;
    _composerExtent.value = value;
    // The open anchor waits for the first reserve: applied earlier, the
    // reserve arriving a frame later would move the anchored header.
    if (!_openAnchored) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _anchorOnOpen());
    }
  }

  final List<AttachmentDraft> _attachments = [];
  Future<void> _pasteTail = Future<void>.value();

  /// The server answered that it has no `groups.attachment.upload`
  /// (-32601): files take the Dashboard path for the rest of the visit.
  bool _storeMissing = false;
  bool get _storeUploads => widget.fileStore != null && !_storeMissing;

  /// The composer's files came from the stored draft and were not touched.
  bool _restoredDraftFiles = false;
  final Set<String> _answering = {};

  /// Prompts open in members' sessions (latest probe), and the ones being
  /// answered. [_promptEpoch] discards a probe that started before an
  /// answer landed, so an answered card never comes back from a stale read.
  List<RoomMemberPrompt> _prompts = const [];
  final Set<String> _promptBusy = {};
  int _promptEpoch = 0;
  bool _probing = false;
  bool _probeAgain = false;

  /// A member whose turn cannot start because its room session has no live
  /// runtime (latest probe), and the single in-flight resume of it.
  RoomMemberStall? _stall;
  bool _stallProbing = false;
  bool _stallAgain = false;
  bool _resuming = false;
  bool _compressing = false;
  final Set<String> _retrying = {};

  /// `groups.discard` in flight, by task id.
  final Set<String> _discarding = {};

  /// A `groups.continue` is in flight.
  bool _continuing = false;

  /// Words parked per place the composer is not in (null key: the room),
  /// as read from or written to [RoomThreadDraftStore].
  final Map<String?, String> _parked = {};
  Animation<double>? _coverAnimation;
  bool _stopping = false;

  /// When the server accepted «stop all», and the log head at that moment.
  /// The idle header pill says «Room stopped» for a short while unless the
  /// room works again or someone writes (see [_showsStopped]).
  DateTime? _stoppedAt;
  int? _stoppedHead;
  Timer? _stoppedTimer;
  static const _stoppedLineFor = Duration(minutes: 2);
  bool _pickerOpen = false;
  String? _threadId;

  /// The message the owner tapped reply on: shown in the banner («Respondiendo
  /// a…»). The reply goes in the same thread with the @mention; Console
  /// sends no `reply_to`. Cleared with the thread.
  ({String eventId, String label})? _replyTarget;

  /// When the room was last read successfully, or when polling (re)started.
  /// The room counts as stale only once this is [roomStaleAfter] old and a
  /// read failed; a single failed poll never shows anything.
  late DateTime _freshAt;
  bool _stale = false;
  int? _lastSeenSeq;
  bool _lastSeenLoaded = false;
  RoomNotificationLevel _notifications = RoomNotificationLevel.all;

  /// Messages sent from this screen that the server has not acknowledged
  /// yet, in the order the user sent them. They show at once as local
  /// bubbles; one worker delivers them strictly in order.
  final List<_OutgoingMessage> _outbox = [];
  int _outboxVersion = 0;
  bool _draining = false;
  Timer? _draftTimer;
  bool _draftDirty = false;
  bool _restoringDraft = false;
  bool _foreground = true;

  /// Sends of this app still waiting for the server, by attempt id. They
  /// outlive the screen that started them, so re-entering the room waits
  /// for their outcome instead of reading a log that predates them.
  static final Map<String, Future<bool>> _inFlightSends = {};

  /// Ids of the queued messages some screen of this app holds in its
  /// outbox right now. A stored message is put back in an outbox only
  /// while no screen holds it, so one message is never delivered by two.
  static final Set<String> _liveQueued = {};

  /// Moves when a closed screen lets go of messages it could not deliver:
  /// the open screen of that room takes them over.
  static final ValueNotifier<int> _queueReleased = ValueNotifier<int>(0);

  RoomOutboxStore? get _queue {
    final Object? store = widget.drafts;
    return store is RoomOutboxStore ? store : null;
  }

  /// A stored draft bound to a send attempt, kept out of the composer until
  /// the room proves whether that send landed: a sent text must never come
  /// back as a draft, and an unsent one must never be lost.
  _HeldDraft? _heldDraft;

  /// Composer text typed while [_heldDraft] was unresolved and the screen
  /// closed; written once the held draft is settled.
  String? _typedWhileHeld;
  bool _sentWhileHeld = false;
  bool _settlingHeld = false;

  /// `groups.changed` of the connection, while the room is open.
  StreamSubscription<TuiGatewayEvent>? _changes;

  /// The last read's `groups.state` said the backend pushes this room's
  /// changes (`change_events`).
  bool _pushes = false;

  /// Broadcasts already read for: the same `groups.changed` reaches the
  /// app once per socket open to its backend (Hermes Desktop keeps the last
  /// 64 ids, `canonical-group-workspace.tsx` `seenBroadcasts`).
  final Set<String> _seenBroadcasts = {};

  String get _roomKey => roomPrefsKey(_room);
  DateTime get _now => (widget.clock ?? DateTime.now)();
  List<HostedGroupEvent> get _events => _log?.events ?? const [];

  @visibleForTesting
  RoomLogPoller get poller => _poller;

  void _onDraftDisclosureChanged() {
    if (!mounted) return;
    if (AppLockSensitiveReadFence.capture().isCurrent) {
      unawaited(_restoreDraft());
    } else if (!_draftDirty && _restoredDraftText == _composer.text) {
      _restoringDraft = true;
      _composer.clear();
      _restoringDraft = false;
      if (_restoredDraftFiles) {
        _restoredDraftFiles = false;
        setState(_attachments.clear);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    AppLockSensitiveReadFence.changes.addListener(_onDraftDisclosureChanged);
    WidgetsBinding.instance.addObserver(this);
    _freshAt = _now;
    _poller = RoomLogPoller(
      tick: _tick,
      onDelta: (_) {},
      onError: (error) => _refreshFailed(error, via: 'poll'),
      // Pushes move the room between reads: polls are only a backstop.
      backstop: () => _pushes && (widget.pushesLive?.call() ?? false),
      timer: widget.pollTimer,
      backoff: RoomPollBackoff(clock: () => _now),
    );
    _changes = widget.changes?.listen(_onGroupsChanged, onError: (Object _) {});
    // Text, focus and dictation rebuild only the composer area (a
    // ListenableBuilder in build), never the whole screen.
    _composer.addListener(_onComposerChanged);
    _queueReleased.addListener(_onQueueReleased);
    unawaited(_loadLocal());
    unawaited(_restoreDraft());
    unawaited(_probePrompts());
    unawaited(_probeStall());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Pause polling while another route covers the room.
    final animation = ModalRoute.of(context)?.secondaryAnimation;
    if (!identical(animation, _coverAnimation)) {
      _coverAnimation?.removeStatusListener(_onCoverChanged);
      _coverAnimation = animation;
      animation?.addStatusListener(_onCoverChanged);
      _poller.setVisible(animation == null || animation.isDismissed);
      _coverVisible = animation == null || animation.isDismissed;
      _syncPresence();
    }
  }

  void _onCoverChanged(AnimationStatus status) {
    final visible = status == AnimationStatus.dismissed;
    if (visible && !_poller.active) _restartStaleClock();
    _poller.setVisible(visible);
    _syncAgoTick();
    _coverVisible = visible;
    _syncPresence();
  }

  /// The room is present only on screen with the app in the foreground
  /// (another route, the App Lock or the background hide it). Coming back
  /// after a long enough absence arms the divider for what arrived
  /// meanwhile; it is applied by the next read while present.
  void _syncPresence() {
    final visible = _foreground && _coverVisible;
    final wasPresent = _presence.present;
    if (!visible) {
      if (wasPresent) _awaySeq = _log?.latestSeq;
      _presence.hide();
    } else if (!wasPresent) {
      // What arrives while hidden is never "while you read": the next read
      // moves the pill's baseline past it.
      _rebasePending = true;
      if (_presence.show()) _returnFrom = _awaySeq;
    }
    if (wasPresent != _presence.present && mounted) setState(() {});
  }

  /// Back after leaving: what other members wrote meanwhile gets the
  /// divider (and the landing when the reader was following); it is never
  /// counted by the pill.
  void _applyReturn() {
    if (!_presence.present || !mounted) return;
    final rebase = _rebasePending;
    _rebasePending = false;
    final from = _returnFrom;
    _returnFrom = null;
    final reading = _reading;
    if (from == null) {
      if (rebase && reading != null) {
        final latest = _log?.latestSeq ?? 0;
        if (latest != reading.ceiling) {
          setState(
            () => _reading = (boundary: reading.boundary, ceiling: latest),
          );
        }
      }
      return;
    }
    final latest = _log?.latestSeq ?? 0;
    final news = _events.any(
      (e) =>
          e.sequence > from &&
          e.sequence <= latest &&
          unreadCounts(roomEventUnreadKind(e)),
    );
    if (!news) return;
    setState(() {
      _lastSeenSeq = from;
      _lastSeenLoaded = true;
      _arrivedThroughSeq = latest;
      if (reading == null) {
        _landPending = true;
      } else {
        _reading = (boundary: reading.boundary, ceiling: latest);
      }
    });
  }

  /// Start of the idle status line's relative age ("… · 8 min ago"), as
  /// last painted; null when the line shows no age.
  DateTime? _agoSince;
  DateTime? _agoTimerSince;
  Timer? _agoTimer;

  /// Whether the relative-age repaint is scheduled.
  @visibleForTesting
  bool get ageTickArmed => _agoTimer?.isActive ?? false;

  Duration? _agoTickDelay;
  int _agoTicks = 0;

  /// Delay of the last armed repaint (null before the first).
  @visibleForTesting
  Duration? get ageTickDelay => _agoTickDelay;

  /// Age repaints fired so far.
  @visibleForTesting
  int get ageTicks => _agoTicks;

  /// Repaints the relative age when its label next changes (a minute, an
  /// hour or a day later), only while the room is on screen: no timer runs
  /// in the background or under another route.
  void _armAgoTick() {
    final since = _agoSince;
    if (since == null || !_poller.active) {
      _agoTimer?.cancel();
      _agoTimer = null;
      return;
    }
    if (_agoTimer != null && _agoTimerSince == since) return;
    _agoTimer?.cancel();
    _agoTimerSince = since;
    final delay = _agoTickDelay = roomAgoNextChange(_now.difference(since));
    _agoTimer = Timer(delay, () {
      _agoTimer = null;
      _agoTicks += 1;
      if (mounted && _poller.active) setState(() {});
    });
  }

  /// Visibility changed: stop the age timer, or repaint a fresh age (which
  /// arms it again) when the room is back on screen.
  void _syncAgoTick() {
    if (!_poller.active) {
      _agoTimer?.cancel();
      _agoTimer = null;
    } else if (_agoSince != null && mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (foreground) _restartStaleClock();
    _poller.setForeground(foreground);
    _syncAgoTick();
    _syncPresence();
    if (!foreground) {
      _flushDraft();
      _markSeen();
    }
  }

  Future<void> _loadLocal() async {
    final seen = await widget.prefs.lastSeenSeq(_roomKey);
    final level = await widget.prefs.notificationLevel(_roomKey);
    if (!mounted) return;
    setState(() {
      _lastSeenSeq = seen;
      _lastSeenLoaded = true;
      _notifications = level;
      _arrivedThroughSeq ??= _log?.latestSeq;
      _landPending = true;
    });
    Set<String> dismissed = const {};
    try {
      dismissed = await widget.prefs.dismissedTasks(_roomKey);
    } catch (_) {
      // Unreadable local state only means nothing is dismissed.
    }
    if (!mounted) return;
    setState(() {
      _dismissedTasks = {..._dismissedTasks, ...dismissed};
      _localLoaded = true;
    });
  }

  /// Dismisses a failed-task card on this device. Keyed by the exact task,
  /// so a later failure (new task id) always shows again.
  void _dismissTask(String taskId) {
    final next = {..._dismissedTasks, taskId};
    setState(() => _dismissedTasks = next);
    unawaited(
      widget.prefs
          .setDismissedTasks(_roomKey, next)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  /// Retries the server is still recovering by itself: not failures yet.
  Set<String> get _recoveringRetries =>
      roomRecoveringRetryTasks(_driver, _events);

  List<RoomRetryAction> get _visibleRetries {
    final recovering = _recoveringRetries;
    return [
      for (final r in _driver?.retries ?? const <RoomRetryAction>[])
        if (!_dismissedTasks.contains(r.taskId) &&
            !recovering.contains(r.taskId))
          r,
    ];
  }

  /// Marks as seen what the transcript has shown: the log head, but never
  /// past the newest sequence a built transcript held. A room opened
  /// without a log (no view read it in this session) marks nothing until
  /// its first read is on screen.
  void _markSeen() {
    final latest = _log?.latestSeq;
    if (latest == null) return;
    final shown = latest < _builtThroughSeq ? latest : _builtThroughSeq;
    if (shown > 0) {
      unawaited(widget.prefs.setLastSeenSeq(_roomKey, shown));
    }
  }

  /// `groups.changed`: one naming this room, or naming none (something
  /// process-wide moved), reads the room now, as Hermes Desktop's open room
  /// does (`canonical-group-workspace.tsx`). A `broadcast_id` already read
  /// for is a copy of the same push and reads nothing; a push without one
  /// (an older backend) always reads.
  void _onGroupsChanged(TuiGatewayEvent event) {
    if (event.type != 'groups.changed' || !mounted) return;
    final rooms = event.payload['room_ids'];
    if (rooms is List && !rooms.contains(_room.roomId)) return;
    final id = event.payload['broadcast_id'];
    if (id is String && id.isNotEmpty) {
      if (!_seenBroadcasts.add(id)) return;
      if (_seenBroadcasts.length > 64) {
        _seenBroadcasts.remove(_seenBroadcasts.first);
      }
    }
    _poller.readNow();
  }

  Future<({RoomLogDelta delta, bool working})> _tick() async {
    final previous = _room;
    final firstRead = _log == null;
    final previousLatest = _log?.latestSeq ?? 0;
    final result = await widget.gateway.read(previous);
    final log = result.log;
    if (!mounted ||
        log == null ||
        result.room.roomId != previous.roomId ||
        result.room.authorityGatewayId != previous.authorityGatewayId ||
        result.room.authorityEpoch != previous.authorityEpoch ||
        result.room.revision < previous.revision) {
      throw const FormatException('room refresh authority changed');
    }
    _pushes = result.changeEvents;
    final added = [
      for (final e in log.events)
        if (e.sequence > previousLatest) e,
    ];
    final reset = log.latestSeq < previousLatest;
    if (reset) {
      _reading = null;
      _transcriptScroll.releaseLanding();
    }
    final driverChanged = !_sameDriver(_driver, result.driverStatus);
    _freshAt = _now;
    if (firstRead ||
        added.isNotEmpty ||
        reset ||
        driverChanged ||
        result.room.revision != previous.revision ||
        _stale) {
      setState(() {
        _room = result.room;
        _log = log;
        // Opened without a log: what this first read holds is what was
        // there when the reader arrived, as the log handed in at open.
        if (firstRead) _arrivedThroughSeq ??= log.latestSeq;
        _driver = result.driverStatus ?? _driver;
        _stale = false;
        _answering.removeWhere(
          (id) => !(_driver?.approvals.any((a) => a.requestId == id) ?? false),
        );
      });
    } else if (_driver?.working ?? false) {
      // Working timers (elapsed) still tick visually; an idle room schedules
      // no frame on a quiet poll.
      setState(() {});
    }
    if ((added.isNotEmpty || reset || driverChanged) && _reading == null) {
      // Following: what just arrived pins the list to the bottom.
      _transcriptScroll.requestFollow();
    }
    if (added.isNotEmpty || reset) _retirePublishedOutbox();
    _applyReturn();
    _settleHeldDraftFromLog();
    unawaited(_probePrompts());
    unawaited(_probeStall());
    if (result.room.disbanded && mounted) Navigator.of(context).maybePop();
    return (
      delta: RoomLogDelta(added: added, log: log, reset: reset),
      working: result.driverStatus?.working ?? false,
    );
  }

  static bool _sameDriver(RoomDriverStatus? a, RoomDriverStatus? b) {
    if (a == null || b == null) return a == b;
    if (a.working != b.working ||
        a.blocked != b.blocked ||
        a.running != b.running ||
        a.pendingActions.length != b.pendingActions.length) {
      return false;
    }
    for (var i = 0; i < a.pendingActions.length; i++) {
      if (a.pendingActions[i] != b.pendingActions[i]) return false;
    }
    if (a.counts.length != b.counts.length) return false;
    for (final entry in a.counts.entries) {
      if (b.counts[entry.key] != entry.value) return false;
    }
    return true;
  }

  Future<void> refresh() async {
    try {
      await _tick();
    } catch (error) {
      _refreshFailed(error, via: 'refresh');
    }
  }

  /// Silence tolerated before the room shows itself as reconnecting:
  /// time since the last successful read, not a count of failed polls.
  ///
  /// * The idle poll cadence tops out at 15 s (`RoomPollBackoff.slow`), so
  ///   one lost idle tick plus the retry that succeeds already lands ~30 s
  ///   after the last good read; anything shorter flags a single blip.
  /// * 45 s is the silence the client already tolerates before calling the
  ///   socket half-open (`TuiGatewayClient.defaultHeartbeatDeadline`, the
  ///   same as Desktop, sized against the server's 30 s send deadline). The
  ///   room never looks less healthy than the connection itself does.
  static const roomStaleAfter = Duration(seconds: 45);

  void _restartStaleClock() {
    // A stale room stays flagged until a read succeeds; otherwise paused
    // time (background, covered by another route) is not silence.
    if (!_stale) _freshAt = _now;
  }

  void _refreshFailed(Object error, {required String via}) {
    if (!mounted) return;
    // Which call failed and how, for device logs; never any content.
    debugPrint('room refresh failed ($via): ${roomRefreshFailureKind(error)}');
    final stale = _now.difference(_freshAt) >= roomStaleAfter;
    if (stale != _stale) setState(() => _stale = stale);
  }

  // ── Draft ────────────────────────────────────────────────────────────

  String? _restoredDraftText;
  SensitiveReadTicket? _heldDisclosureTicket;
  bool _draftRestoreRunning = false;
  Future<void> _restoreDraft() async {
    if (_draftRestoreRunning) return;
    final ticket = AppLockSensitiveReadFence.capture();
    if (!ticket.isCurrent) return;
    _draftRestoreRunning = true;
    final store = widget.drafts;
    if (store == null) {
      _draftRestoreRunning = false;
      return;
    }
    try {
      // The queued messages first: a stored draft bound to one of them is
      // that message's own text, and the queue delivers it.
      final queued = await _restoreQueue(applyReturned: false);
      if (!mounted || !ticket.isCurrent) return;
      final draft = await store.load();
      if (!mounted || !ticket.isCurrent) return;
      if (draft.missingFiles.isNotEmpty) {
        // Said once, and the draft stored again without them: the text is
        // never sent as if it still carried its files.
        _notice(
          Strings.of(context).roomAttachLost(draft.missingFiles.join(', ')),
          kind: HermesNoticeKind.warning,
        );
      }
      // A draft bound to a send attempt is that send's text, kept until the
      // server acknowledged it. The log this screen opened with may predate
      // the send (or the send may still be in flight from the screen the
      // user just left), so it stays out of the composer until the room
      // proves the send did not land.
      final prepared = draft.preparedId;
      // A send of files alone is held too: it may have landed already.
      if (prepared != null &&
          (draft.text.isNotEmpty || draft.files.isNotEmpty)) {
        _heldDisclosureTicket = ticket;
        final held = (
          text: draft.text,
          sent: draft.preparedText ?? draft.text,
          threadId: draft.threadId,
          preparedId: prepared,
          files: draft.files,
        );
        _heldDraft = held;
        if (queued.contains(prepared)) {
          // The outbox holds that send: only what was typed after it is
          // still a draft.
          _resolveHeldDraft(held, published: true);
          return;
        }
        await _settleHeldDraft();
        return;
      }
      final lostFiles = draft.missingFiles.isNotEmpty;
      if (_draftDirty) return;
      _restoringDraft = true;
      _threadId = draft.threadId;
      _composer.text = draft.text;
      _restoredDraftText = draft.text;
      _restoringDraft = false;
      if (draft.files.isNotEmpty) {
        _restoredDraftFiles = true;
        setState(() {
          _attachments
            ..clear()
            ..addAll(draft.files);
        });
      }
      // Stored again without the files that are gone.
      if (lostFiles) {
        _draftDirty = true;
        _flushDraft();
      }
    } catch (_) {
      // Never overwrite an unreadable draft.
    } finally {
      _draftRestoreRunning = false;
      // After the stored draft is in place, never before: it would be
      // taken for typed text and replace that draft.
      if (mounted) _applyReturnedQueue();
      if (!ticket.isCurrent &&
          AppLockSensitiveReadFence.capture().isCurrent &&
          mounted) {
        unawaited(_restoreDraft());
      }
    }
  }

  String? _heldDurableEventId(String preparedId) {
    try {
      return HostedGroupSendAttempt.forClientEvent(preparedId).durableEventId;
    } catch (_) {
      return null;
    }
  }

  /// Decides the held draft: first from a send of this app still in flight,
  /// then from a fresh read of the room. Runs on even after the screen
  /// closed. An unreadable room keeps it held (and stored) for a later poll.
  Future<void> _settleHeldDraft() async {
    if (_settlingHeld) return;
    _settlingHeld = true;
    try {
      await _settleHeldDraftOnce();
    } finally {
      _settlingHeld = false;
    }
  }

  Future<void> _settleHeldDraftOnce() async {
    final ticket = _heldDisclosureTicket ?? AppLockSensitiveReadFence.capture();
    if (!ticket.isCurrent) return;
    final held = _heldDraft;
    if (held == null) return;
    final durable = _heldDurableEventId(held.preparedId);
    if (durable == null) return _resolveHeldDraft(held, published: false);
    final inFlight = _inFlightSends[held.preparedId];
    if (inFlight != null && await inFlight) {
      if (!ticket.isCurrent) return;
      return _resolveHeldDraft(held, published: true);
    }
    if (_isPublished(durable)) {
      return _resolveHeldDraft(held, published: true);
    }
    if (mounted) {
      // A refresh shows the room as it is now and settles the draft from it.
      try {
        await _tick();
      } catch (_) {
        // Still held; the next poll decides while the room stays open.
      }
      if (mounted || !identical(_heldDraft, held)) return;
    }
    final HostedGroupWorkspaceReadback result;
    try {
      result = await widget.gateway.read(_room);
    } catch (_) {
      return _keepTypedWithHeldDraft(held);
    }
    if (!ticket.isCurrent) return;
    final log = result.log;
    if (log == null || result.room.roomId != _room.roomId) {
      return _keepTypedWithHeldDraft(held);
    }
    _resolveHeldDraft(
      held,
      published: log.events.any((e) => e.eventId == durable),
    );
  }

  /// The room closed and could not be read: keep what was typed next to the
  /// still-unproven send, bound to it, so the next visit decides both.
  void _keepTypedWithHeldDraft(_HeldDraft held) {
    if (_heldDisclosureTicket?.isCurrent == false) return;
    final typed = _typedWhileHeld;
    final store = widget.drafts;
    if (!identical(_heldDraft, held) ||
        store == null ||
        typed == null ||
        typed.trim().isEmpty) {
      return;
    }
    _heldDraft = null;
    // Still bound to the unproven send, which is only the leading part: if
    // the send turns out to have landed, the text typed after it stays.
    unawaited(
      store
          .save(
            '${held.text}\n$typed',
            threadId: held.threadId,
            preparedId: held.preparedId,
            preparedText: held.sent,
            files: held.files,
          )
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  /// A fresh log from a poll or a send settles the held draft too.
  void _settleHeldDraftFromLog() {
    final held = _heldDraft;
    if (held == null || _inFlightSends.containsKey(held.preparedId)) return;
    final durable = _heldDurableEventId(held.preparedId);
    _resolveHeldDraft(
      held,
      published: durable != null && _isPublished(durable),
    );
  }

  void _resolveHeldDraft(_HeldDraft held, {required bool published}) {
    if (_heldDisclosureTicket?.isCurrent == false) return;
    if (!identical(_heldDraft, held)) return;
    _heldDraft = null;
    final store = widget.drafts;
    if (store == null) return;
    if (published) {
      // Only the send landed; text typed after it on an earlier visit is
      // still unsent and stays a draft.
      final earlier = _typedAfterSend(held);
      unawaited(
        store
            .clear(preparedId: held.preparedId)
            .then<void>((_) {}, onError: (Object _) {}),
      );
      if (mounted) {
        if (earlier.trim().isNotEmpty) {
          final typed = _draftDirty ? _composer.text : '';
          _restoringDraft = true;
          _composer.text = _joinDraft(earlier, typed);
          _restoringDraft = false;
          _draftDirty = true;
        }
        _flushDraft();
      } else {
        final kept = _joinDraft(earlier, _typedWhileHeld ?? '');
        if (kept.trim().isNotEmpty) {
          unawaited(
            store
                .save(kept, threadId: _threadId)
                .then<void>((_) {}, onError: (Object _) {}),
          );
        }
      }
      return;
    }
    if (!mounted) {
      final typed = _typedWhileHeld;
      if (typed != null && typed.trim().isNotEmpty) {
        unawaited(
          store
              .save(
                '${held.text}\n$typed',
                threadId: held.threadId,
                files: held.files,
              )
              .then<void>((_) {}, onError: (Object _) {}),
        );
      }
      return;
    }
    final typed = _draftDirty ? _composer.text : '';
    _restoringDraft = true;
    _threadId ??= held.threadId;
    _composer.text = typed.trim().isEmpty ? held.text : '${held.text}\n$typed';
    _restoringDraft = false;
    // The unsent message's files come back with its text.
    final picked = _attachments.isNotEmpty;
    if (held.files.isNotEmpty) {
      setState(() {
        for (final file in held.files) {
          if (!_attachments.any((a) => a.localId == file.localId)) {
            _attachments.add(file);
          }
        }
      });
    }
    // The stored slot may hold newer text now; keep both in the store.
    if (typed.trim().isNotEmpty || _sentWhileHeld || picked) {
      _draftDirty = true;
      _flushDraft();
    }
  }

  void _onComposerChanged() {
    if (!_restoringDraft && widget.drafts != null) {
      _draftDirty = true;
      _draftTimer?.cancel();
      _draftTimer = Timer(const Duration(milliseconds: 350), _flushDraft);
    }
  }

  void _flushDraft() {
    _draftTimer?.cancel();
    final store = widget.drafts;
    // Never overwrite a held draft before it is settled.
    if (!_draftDirty || store == null || _heldDraft != null) return;
    // The composer's files are stored with its text: a file restored from
    // the draft keeps its private copy until it is sent or removed.
    unawaited(
      store
          .save(
            _composer.text,
            threadId: _threadId,
            files: List.of(_attachments),
          )
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  @override
  void dispose() {
    AppLockSensitiveReadFence.changes.removeListener(_onDraftDisclosureChanged);
    WidgetsBinding.instance.removeObserver(this);
    _coverAnimation?.removeStatusListener(_onCoverChanged);
    _agoTimer?.cancel();
    _liveTimer?.cancel();
    _stoppedTimer?.cancel();
    _poller.dispose();
    unawaited(_changes?.cancel());
    if (_heldDraft != null && _draftDirty) {
      _typedWhileHeld = _composer.text;
      // Settles in the background so the typed text is written.
      unawaited(_settleHeldDraft());
    }
    _flushDraft();
    // Failed messages are not sent after the screen closes: their files
    // stay only where a stored draft still names them.
    for (final message in _outbox) {
      if (message.failed) _abandonQueued(message);
    }
    _queueReleased.removeListener(_onQueueReleased);
    _markSeen();
    _composer.removeListener(_onComposerChanged);
    _composer.dispose();
    _focus.dispose();
    _transcriptFocus.dispose();
    _highlightTimer?.cancel();
    _transcriptScroll.dispose();
    _composerExtent.dispose();
    super.dispose();
  }

  // ── Actions ──────────────────────────────────────────────────────────

  void _notice(String text, {HermesNoticeKind kind = HermesNoticeKind.error}) {
    HermesNotice.of(
      context,
    ).showSnackBar(SnackBar(content: Text(text)), kind: kind);
  }

  void _apply(HostedGroupWorkspaceReadback result) {
    if (!mounted) return;
    setState(() {
      _room = result.room;
      if (result.log != null) _log = result.log;
      if (result.driverStatus != null) _driver = result.driverStatus;
      if (result.log != null) {
        _freshAt = _now;
        _stale = false;
      }
    });
    if (result.log != null) {
      _retirePublishedOutbox();
      _settleHeldDraftFromLog();
    }
  }

  bool _isPublished(String durableEventId) =>
      _events.any((e) => e.eventId == durableEventId);

  /// A send whose acknowledgement failed but whose event is in the log did
  /// land: drop its local bubble and retire its stored draft, exactly once.
  void _retirePublishedOutbox() {
    if (_outbox.isEmpty) return;
    final published = {for (final e in _events) e.eventId};
    final landed = [
      for (final m in _outbox)
        if (published.contains(m.attempt.durableEventId)) m,
    ];
    if (landed.isEmpty) return;
    for (final m in landed) {
      _retireQueued(m);
      unawaited(
        widget.drafts
                ?.clear(preparedId: m.attempt.clientEventId)
                .then<void>((_) {}, onError: (Object _) {}) ??
            Future<void>.value(),
      );
    }
    // Messages held back only behind a send that did land may go now.
    for (final m in _outbox) {
      m.failed = false;
    }
    _outboxVersion++;
    if (mounted) setState(() {});
    if (_outbox.isNotEmpty) unawaited(_drain());
  }

  Future<void> _stop() async {
    if (_stopping || !widget.capabilities.canStop) return;
    final s = Strings.of(context);
    final ok = await showHermesConfirmDialog(
      context: context,
      title: s.roomStopConfirmTitle,
      message: s.roomStopConfirmBody,
      confirmLabel: s.roomStopConfirm,
      cancelLabel: s.roomCancel,
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _stopping = true);
    try {
      _apply(await widget.gateway.stop(_room));
      // QA: the stop landed but nothing said so, and the owner could not tell
      // it worked. The header line keeps saying it once the room is idle
      // (inline, so no notice covers the header); screen readers hear it now.
      if (mounted) {
        setState(() {
          _stoppedAt = _now;
          _stoppedHead = _events.isEmpty ? null : _events.last.sequence;
        });
        // The idle header has nothing else to repaint it when the line ends.
        _stoppedTimer?.cancel();
        _stoppedTimer = Timer(_stoppedLineFor, () {
          if (mounted) setState(() {});
        });
        AppFeedback.notify(
          context,
          FeedbackKind.routine,
          s.roomActivityStopLine,
        );
      }
      await refresh();
    } catch (_) {
      if (mounted) _notice(s.roomActionFailed);
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  Future<void> _approve(RoomApprovalAction action, String choice) async {
    // Idempotent per request_id: one answer in flight, only offered choices.
    if (!action.offers(choice) || _answering.contains(action.requestId)) return;
    final s = Strings.of(context);
    setState(() => _answering.add(action.requestId));
    try {
      await widget.gateway.approve(_room, action: action, choice: choice);
      await refresh();
      // The answer landed: never leave the card disabled if the server still
      // lists the request (a quiet poll does not clear [_answering]).
      if (mounted) setState(() => _answering.remove(action.requestId));
    } catch (_) {
      await refresh();
      final stillPending =
          _driver?.approvalFor(
            taskId: action.taskId,
            requestId: action.requestId,
          ) !=
          null;
      if (mounted) {
        setState(() => _answering.remove(action.requestId));
        // Answered elsewhere (Desktop, notification) counts as success.
        if (stillPending) _notice(s.roomActionFailed);
      }
    }
  }

  // ── Team settings, Continue, Discard (Hermes 0.23.4) ────────────────

  Future<void> _openTeam() async {
    final team = widget.gateway;
    if (team is! RoomTeamGateway) return;
    final teamGateway = team as RoomTeamGateway;
    final s = Strings.of(context);
    final saved = await showRoomTeamSettingsSheet(
      context,
      room: _room,
      load: () => teamGateway.readTeam(_room),
      profileFor: widget.profileFor,
      routingModes: _driver?.routingModes,
      onSave: widget.capabilities.canEditTeam
          ? (save) => teamGateway.setTeam(
              _room,
              eventId: save.eventId,
              purpose: save.purpose,
              notes: save.notes,
              routing: save.routing,
              leadMemberId: save.leadMemberId,
            )
          : null,
    );
    if (!saved || !mounted) return;
    _notice(s.roomCtxSaved, kind: HermesNoticeKind.success);
    await refresh();
  }

  /// The pause the band offers Continue for: only with `groups.continue`
  /// listed and `max_continues > 0` (ccode `roomGates.continue`).
  RoomPause? get _openPause {
    final max = _driver?.maxContinues ?? 0;
    if (max <= 0) return null;
    // Two passes over the log, once per log update (as Desktop), not once
    // per build.
    final events = _events;
    final cached = _pauseCache;
    if (cached != null &&
        identical(cached.events, events) &&
        cached.max == max) {
      return cached.pause;
    }
    final pause = roomOpenPause(events, max);
    _pauseCache = (events: events, max: max, pause: pause);
    return pause;
  }

  ({List<HostedGroupEvent> events, int max, RoomPause? pause})? _pauseCache;

  Future<void> _continue(PausedDiscussion paused) async {
    final team = widget.gateway;
    if (_continuing ||
        team is! RoomTeamGateway ||
        !widget.capabilities.canContinue ||
        !paused.actionable) {
      return;
    }
    final s = Strings.of(context);
    setState(() => _continuing = true);
    try {
      await (team as RoomTeamGateway).continueDiscussion(
        _room,
        discussionEventId: paused.discussionEventId,
      );
      await refresh();
    } catch (_) {
      await refresh();
      if (mounted) _notice(s.roomActionFailed);
    } finally {
      if (mounted) setState(() => _continuing = false);
    }
  }

  Future<void> _discard(RoomDiscardAction attempt) async {
    final team = widget.gateway;
    if (_discarding.contains(attempt.taskId) ||
        team is! RoomTeamGateway ||
        !widget.capabilities.canDiscard) {
      return;
    }
    if (!await confirmRoomDiscard(context) || !mounted) return;
    // The exact attempt the gateway lists now; a newer one is not this.
    if (_driver?.discardFor(attempt.taskId) != attempt) return;
    final s = Strings.of(context);
    setState(() => _discarding.add(attempt.taskId));
    try {
      await (team as RoomTeamGateway).discard(_room, attempt: attempt);
      await refresh();
    } catch (error) {
      await refresh();
      if (!mounted) return;
      final refusal = roomDiscardRefusalOf(error);
      if (refusal == null) {
        _notice(s.roomActionFailed);
      } else {
        final member = roomMemberById(attempt.memberId, _room.members);
        final name = member == null
            ? attempt.memberId
            : roomSpeakerName(member, null, widget.profileFor(member));
        _notice(roomDiscardRefusalText(s, refusal, name));
      }
    } finally {
      if (mounted) setState(() => _discarding.remove(attempt.taskId));
    }
  }

  List<Widget> _recoveryCards() {
    final driver = _driver;
    if (driver == null) return const [];
    final canDiscard =
        widget.gateway is RoomTeamGateway && widget.capabilities.canDiscard;
    final cards = <Widget>[
      for (final attempt in driver.discards)
        () {
          final member = roomMemberById(attempt.memberId, _room.members);
          return RoomTaskRecoveryCard(
            key: ValueKey('room-inline-discard-${attempt.taskId}'),
            action: attempt,
            member: member,
            profile: member == null ? null : widget.profileFor(member),
            busy: _discarding.contains(attempt.taskId),
            onDiscard: canDiscard ? () => unawaited(_discard(attempt)) : null,
          );
        }(),
    ];
    final pause = _openPause;
    if (pause != null) {
      final canContinue =
          widget.gateway is RoomTeamGateway && widget.capabilities.canContinue;
      cards.add(
        RoomPausedBand(
          key: const ValueKey('room-inline-paused'),
          pause: pause,
          busy: _continuing,
          stopping: _stopping,
          onContinue: canContinue
              ? () => unawaited(_continue(pause.paused))
              : null,
          onStop: widget.capabilities.canStop ? () => unawaited(_stop()) : null,
        ),
      );
    }
    return cards;
  }

  // ── Member prompts ───────────────────────────────────────────────────

  /// Reads members' open prompts while the room works (a blocked member
  /// keeps the driver working) or while a prompt is still shown. An idle
  /// room sends nothing.
  Future<void> _probePrompts() async {
    final source = widget.memberPrompts;
    if (source == null || !mounted) return;
    if (!(_driver?.working ?? false) && _prompts.isEmpty) return;
    if (_probing) {
      _probeAgain = true;
      return;
    }
    _probing = true;
    try {
      do {
        _probeAgain = false;
        final epoch = _promptEpoch;
        List<RoomMemberPrompt> found;
        try {
          found = await source.probe(
            _room,
            skipApprovalIds: {
              for (final a
                  in _driver?.approvals ?? const <RoomApprovalAction>[])
                a.requestId,
            },
          );
        } catch (_) {
          // Unknown is not "nobody waits": keep what is shown.
          continue;
        }
        if (!mounted || epoch != _promptEpoch) continue;
        _setPrompts(found);
      } while (_probeAgain && mounted);
    } finally {
      _probing = false;
    }
  }

  void _setPrompts(List<RoomMemberPrompt> next) {
    final same =
        next.length == _prompts.length &&
        [
          for (var i = 0; i < next.length; i++)
            next[i].key == _prompts[i].key &&
                next[i].runtimeSessionId == _prompts[i].runtimeSessionId,
        ].every((v) => v);
    if (same) return;
    setState(() {
      _prompts = List.unmodifiable(next);
      _promptBusy.removeWhere((k) => !_prompts.any((p) => p.key == k));
    });
  }

  /// One answer in flight per prompt; on success the card goes at once and
  /// the room is read again.
  Future<void> _answerPrompt(
    RoomMemberPrompt prompt,
    Future<void> Function(RoomMemberPromptSource source) send, {
    required String failure,
  }) async {
    final source = widget.memberPrompts;
    if (source == null ||
        !widget.capabilities.canAnswerPrompts ||
        _promptBusy.contains(prompt.key)) {
      return;
    }
    setState(() => _promptBusy.add(prompt.key));
    try {
      await send(source);
      if (!mounted) return;
      _promptEpoch++;
      setState(() {
        _promptBusy.remove(prompt.key);
        _prompts = List.unmodifiable(
          _prompts.where((p) => p.key != prompt.key),
        );
      });
      await refresh();
    } catch (_) {
      if (!mounted) return;
      setState(() => _promptBusy.remove(prompt.key));
      _notice(failure);
      unawaited(_probePrompts());
    }
  }

  Future<void> _cancelWait(RoomMemberPrompt prompt) async {
    final s = Strings.of(context);
    final member = roomMemberById(prompt.memberId, _room.members);
    final name = member == null
        ? prompt.memberId
        : roomSpeakerName(member, null, widget.profileFor(member));
    final ok = await showHermesConfirmDialog(
      context: context,
      title: s.rq1215CancelWaitTitle(name),
      message: s.rq1215CancelWaitBody(name),
      confirmLabel: s.rq1215CancelWait,
      cancelLabel: s.rq1215KeepWaiting,
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _answerPrompt(
      prompt,
      (source) => source.cancelWait(
        prompt,
        expectedTaskId: _openTaskOf(prompt.memberId),
      ),
      failure: s.rq1215CancelWaitFailed,
    );
  }

  // ── Stalled member ───────────────────────────────────────────────────

  /// How long the room log must stay quiet while the driver works before a
  /// member without a live runtime counts as stalled (the driver retries an
  /// unavailable member every 1-30 s, so a healthy turn never waits this
  /// long without the log moving or a runtime appearing).
  static const roomStallAfter = Duration(minutes: 2);

  /// The member the driver is due to run, when the room may be stalled:
  /// working, not blocked or waiting on a human, and the log quiet for
  /// [roomStallAfter]. Same order as upstream `plan_next_task`: the round's
  /// members rotated by the round index, first one without a terminal turn.
  HostedGroupMember? _stallCandidate() {
    final driver = _driver;
    if (driver == null ||
        !driver.working ||
        driver.blocked ||
        driver.needsUser ||
        _prompts.isNotEmpty) {
      return null;
    }
    final events = _events;
    if (events.isEmpty) return null;
    var latest = events.first;
    for (final e in events) {
      if (e.createdAt > latest.createdAt) latest = e;
    }
    if (_now.difference(roomEventTime(latest)) < roomStallAfter) return null;
    final rows = _roundView()?.rows;
    if (rows == null || rows.isEmpty) return null;
    final round = (_roundView()?.round ?? 1) - 1;
    final shift = round % rows.length;
    for (final row in [...rows.skip(shift), ...rows.take(shift)]) {
      if (row.state == RoomTurnState.queued ||
          row.state == RoomTurnState.working) {
        return row.member;
      }
    }
    return null;
  }

  /// Reads (never writes) whether the due member has a live runtime. One
  /// probe at a time; a request during a probe runs once more after it.
  Future<void> _probeStall() async {
    final source = widget.memberPrompts;
    if (source == null || !mounted) return;
    if (_stallProbing) {
      _stallAgain = true;
      return;
    }
    _stallProbing = true;
    try {
      do {
        _stallAgain = false;
        if (_resuming) return;
        final member = _stallCandidate();
        RoomMemberStall? found;
        if (member != null) {
          try {
            found = await source.findStall(_room, member);
          } catch (_) {
            // Unknown is not "stalled": keep what is shown.
            continue;
          }
        }
        if (!mounted) return;
        if (found?.key != _stall?.key) setState(() => _stall = found);
      } while (_stallAgain && mounted);
    } finally {
      _stallProbing = false;
    }
  }

  /// Re-opens only that member's room session after the user confirms,
  /// then re-reads the room. Never runs on its own.
  Future<void> _resumeStall(RoomMemberStall stall) async {
    final source = widget.memberPrompts;
    if (source == null || !widget.capabilities.canAnswerPrompts || _resuming) {
      return;
    }
    final s = Strings.of(context);
    final member = roomMemberById(stall.memberId, _room.members);
    final name = member == null
        ? stall.memberId
        : roomSpeakerName(member, null, widget.profileFor(member));
    final ok = await showHermesConfirmDialog(
      context: context,
      title: s.rr1215ResumeTitle(name),
      message: s.rr1215ResumeBody(name),
      confirmLabel: s.rr1215Resume,
      cancelLabel: s.rr1215KeepAsIs,
    );
    if (!ok || !mounted || _resuming) return;
    setState(() => _resuming = true);
    try {
      await source.resumeStalled(stall);
    } catch (_) {
      if (!mounted) return;
      setState(() => _resuming = false);
      _notice(s.rr1215ResumeFailed(name));
      return;
    }
    if (!mounted) return;
    setState(() => _resuming = false);
    _notice(s.rr1215Resumed(name), kind: HermesNoticeKind.success);
    // The re-read probes again (`_tick`), clearing the banner once the
    // member's runtime is listed.
    await refresh();
  }

  /// Task of the member's open room turn (`turn.started` without a
  /// terminal event), so the interrupt is fenced to that exact turn.
  String? _openTaskOf(String memberId) {
    String? open;
    for (final e in _events) {
      if (e.activity.memberId != memberId) continue;
      if (e.kind == 'turn.started') {
        open = e.activity.taskId;
      } else if (const {
        'turn.settled',
        'turn.failed',
        'turn.cancelled',
        'turn.deferred',
      }.contains(e.kind)) {
        open = null;
      }
    }
    return open;
  }

  /// Whether the idle header pill still confirms the last stop: only while
  /// the room is idle, for [_stoppedLineFor], and until a new message (from
  /// this or another client) shows a new round. Never claims more.
  bool get _showsStopped {
    final at = _stoppedAt;
    if (at == null || (_driver?.working ?? false)) return false;
    if (_now.difference(at) >= _stoppedLineFor) return false;
    final head = _stoppedHead ?? -1;
    return !_events.any(
      (e) =>
          e.sequence > head &&
          (e.kind == 'message.user' || e.kind == 'message.member'),
    );
  }

  Future<void> _retry(String taskId) async {
    if (_retrying.contains(taskId) ||
        !widget.capabilities.canRetry ||
        !(_driver?.offersRetry(taskId) ?? false)) {
      return;
    }
    final s = Strings.of(context);
    setState(() => _retrying.add(taskId));
    try {
      await widget.gateway.retry(_room, taskId: taskId);
      await refresh();
    } catch (_) {
      if (mounted) _notice(s.roomActionFailed);
    } finally {
      if (mounted) setState(() => _retrying.remove(taskId));
    }
  }

  RoomAttachBlock get _attachBlock {
    if (!widget.capabilities.canSend) return RoomAttachBlock.readOnly;
    // Desktop offers the room's own store on the method list alone
    // (`canonical-group-workspace.tsx`, `uploads`), also when members run
    // on another connection: the server then fails such a member's turn
    // visibly (`attachments_unsupported_on_route`).
    if (_storeUploads) return RoomAttachBlock.none;
    return _dashboardBlock;
  }

  /// The Dashboard path's own gate (a server without the room store).
  RoomAttachBlock get _dashboardBlock {
    if (widget.uploader == null) return RoomAttachBlock.noUploader;
    // G1 interim: the staged path is only readable by members running on
    // the room's own gateway.
    final crossGateway = _room.members.any(
      (m) => m.owner.connectionId != _room.authorityGatewayId,
    );
    return crossGateway ? RoomAttachBlock.crossGateway : RoomAttachBlock.none;
  }

  /// Optimistic send: the message shows as a local bubble and the composer
  /// is free again in the same frame; delivery (upload, `groups.send` and
  /// its verified readback) runs behind it, strictly in order.
  void _send(String raw, List<AttachmentDraft> drafts) {
    _stoppedAt = null;
    final text = raw.trim();
    if ((text.isEmpty && drafts.isEmpty) || !widget.capabilities.canSend) {
      return;
    }
    if (RegExp(r'^/[a-z][\w-]*(?:\s|$)', caseSensitive: false).hasMatch(text)) {
      _notice(
        Strings.of(context).roomSlashUnsupported,
        kind: HermesNoticeKind.warning,
      );
      return;
    }
    final thread = _threadId;
    final message = _OutgoingMessage(
      attempt: HostedGroupSendAttempt.forClientEvent(
        const Uuid().v4(),
        threadId: thread,
      ),
      text: text,
      attachments: List.unmodifiable(drafts),
      // Its private copies outlive later draft saves until it leaves the
      // outbox (the chat composer's `retainProducer` path).
      owner: AttachmentOwnershipCoordinator.retainProducer(drafts),
    );
    // Its own durable record first: the composer's stored draft is a single
    // slot that the next send or the next keystroke replaces. Delivery
    // waits for this write.
    _liveQueued.add(message.attempt.clientEventId);
    message.persisted = _persistQueued(message);
    // Until the server acknowledges it, the sent text stays in the stored
    // draft bound to this attempt; the acknowledgement retires exactly it.
    _draftTimer?.cancel();
    _draftDirty = false;
    if (_heldDraft != null) _sentWhileHeld = true;
    unawaited(
      widget.drafts
              ?.save(
                raw,
                threadId: thread,
                preparedId: message.attempt.clientEventId,
                files: drafts,
              )
              .then<void>((_) {}, onError: (Object _) {}) ??
          Future<void>.value(),
    );
    _restoredDraftFiles = false;
    setState(() {
      _outbox.add(message);
      _outboxVersion++;
      _attachments.clear();
      _threadId = null;
      _replyTarget = null;
      _restoringDraft = true;
      _composer.clear();
      _restoringDraft = false;
    });
    // The box is back in the room: the room's own words parked while it
    // answered the thread come back to it.
    if (thread != null) unawaited(_pullParked(null));
    _toBottom();
    unawaited(_drain());
  }

  /// The box arrived at [place] without [_moveBox] (a send left the
  /// thread): the words parked there return to it, in front of anything
  /// typed since, and the slot is emptied. A parked slot only ever holds
  /// the words of a place the box is not in.
  Future<void> _pullParked(String? place) async {
    final store = widget.drafts;
    if (store is! RoomThreadDraftStore) return;
    final parked = store as RoomThreadDraftStore;
    final words = await _parkedFor(parked, place);
    if (!mounted || _threadId != place || words.trim().isEmpty) return;
    _parked[place] = '';
    unawaited(
      parked.saveParked(place, '').then<void>((_) {}, onError: (Object _) {}),
    );
    final typed = _composer.text;
    final text = typed.trim().isEmpty ? words : '$words\n$typed';
    _restoringDraft = true;
    _composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _restoringDraft = false;
    _draftDirty = true;
    _flushDraft();
  }

  void _retrySend(_OutgoingMessage message) {
    if (!message.failed || !_outbox.contains(message)) return;
    setState(() {
      message.failed = false;
      _outboxVersion++;
    });
    unawaited(_drain());
  }

  /// Writes [message] to the room's durable outbox. A storage failure is
  /// not a reason to hold the message back: it is then delivered from
  /// memory, as before.
  Future<void> _persistQueued(_OutgoingMessage message) async {
    final queue = _queue;
    if (queue == null) return;
    try {
      await queue.enqueue(
        message.attempt.clientEventId,
        message.text,
        threadId: message.attempt.threadId,
        files: message.attachments,
      );
    } catch (_) {
      // Delivered from memory.
    }
  }

  /// [message] left the outbox for good (acknowledged, found in the log or
  /// taken back): its durable record goes first, then the private copies
  /// of its files, which that record would otherwise keep alive.
  void _retireQueued(_OutgoingMessage message, {bool keepFiles = false}) {
    _outbox.remove(message);
    final id = message.attempt.clientEventId;
    _liveQueued.remove(id);
    final queue = _queue;
    if (queue == null) {
      if (!keepFiles) _releaseFiles(message);
      return;
    }
    unawaited(
      (message.persisted ?? Future<void>.value())
          .then((_) => queue.dequeue(id))
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(() {
            if (!keepFiles) _releaseFiles(message);
          }),
    );
  }

  /// A closed screen cannot retry [message]: it stays in the durable
  /// outbox and the next visit, or the screen open now, shows it again.
  void _abandonQueued(_OutgoingMessage message) {
    _releaseFiles(message);
    if (_liveQueued.remove(message.attempt.clientEventId)) {
      _queueReleased.value++;
    }
  }

  /// "Edit" on a message that was not sent: its text and files go back to
  /// the composer and it leaves the outbox.
  void _takeBackSend(_OutgoingMessage message) {
    if (!message.failed || !_outbox.contains(message)) return;
    final typed = _composer.text;
    setState(() {
      for (final file in message.attachments) {
        if (!_attachments.any((a) => a.localId == file.localId)) {
          _attachments.add(file);
        }
      }
      _restoringDraft = true;
      _composer.text = _joinDraft(message.text, typed);
      _restoringDraft = false;
      // The composer's stored draft names the files before the outbox
      // record that kept them is dropped.
      _draftDirty = true;
      _flushDraft();
      _retireQueued(message, keepFiles: true);
      _outboxVersion++;
    });
    // The composer owns the copies now; only the outbox's hold is dropped.
    final owner = message.owner;
    if (owner != null) {
      message.owner = null;
      unawaited(
        AttachmentOwnershipCoordinator.releaseProducer(
          owner,
          (_) async {},
        ).then<void>((_) {}, onError: (Object _) {}),
      );
    }
    unawaited(
      widget.drafts
              ?.clear(preparedId: message.attempt.clientEventId)
              .then<void>((_) {}, onError: (Object _) {}) ??
          Future<void>.value(),
    );
  }

  bool _queueRestoreRunning = false;

  /// Puts the stored messages no screen holds back in the outbox, marked
  /// "Not sent": the user retries or edits each one. One whose file is gone
  /// from the device goes back to the composer instead, and says so: it is
  /// never sent without that file. Answers the ids the queue owns.
  Future<Set<String>> _restoreQueue({bool applyReturned = true}) async {
    final queue = _queue;
    if (queue == null) return const {};
    if (_queueRestoreRunning) return {..._liveQueued};
    _queueRestoreRunning = true;
    try {
      final List<RoomQueuedSend> entries;
      try {
        entries = await queue.queued();
      } catch (_) {
        return {..._liveQueued};
      }
      final owned = <String>{..._liveQueued};
      if (!mounted) return owned;
      final restored = <_OutgoingMessage>[];
      final returned = <RoomQueuedSend>[];
      for (final entry in entries) {
        if (_liveQueued.contains(entry.id)) continue;
        owned.add(entry.id);
        if (entry.missingFiles.isNotEmpty) {
          returned.add(entry);
          continue;
        }
        final HostedGroupSendAttempt attempt;
        try {
          attempt = HostedGroupSendAttempt.forClientEvent(
            entry.id,
            threadId: entry.threadId,
          );
        } catch (_) {
          returned.add(entry);
          continue;
        }
        _liveQueued.add(entry.id);
        restored.add(
          _OutgoingMessage(
              attempt: attempt,
              text: entry.text,
              attachments: List.unmodifiable(entry.files),
              owner: AttachmentOwnershipCoordinator.retainProducer(entry.files),
            )
            ..failed = true
            ..persisted = Future<void>.value(),
        );
      }
      if (restored.isEmpty && returned.isEmpty) return owned;
      setState(() {
        _outbox.addAll(restored);
        _outboxVersion++;
      });
      _returnedQueue.addAll(returned);
      if (applyReturned) _applyReturnedQueue();
      // One that did land while the app was away is dropped from the log.
      _retirePublishedOutbox();
      return owned;
    } finally {
      _queueRestoreRunning = false;
    }
  }

  /// Stored messages that cannot be delivered as they were (a file of
  /// theirs is gone from the device): back to the composer, said once.
  final List<RoomQueuedSend> _returnedQueue = [];

  void _applyReturnedQueue() {
    if (_returnedQueue.isEmpty) return;
    final returned = List.of(_returnedQueue);
    _returnedQueue.clear();
    final lost = [for (final entry in returned) ...entry.missingFiles];
    setState(() {
      for (final entry in returned) {
        for (final file in entry.files) {
          if (!_attachments.any((a) => a.localId == file.localId)) {
            _attachments.add(file);
          }
        }
        if (entry.text.isNotEmpty) {
          _restoringDraft = true;
          _composer.text = _joinDraft(_composer.text, entry.text);
          _restoringDraft = false;
        }
      }
    });
    // The composer's stored draft names the text and the files before the
    // queue records that kept them are dropped.
    _draftDirty = true;
    _flushDraft();
    final queue = _queue;
    for (final entry in returned) {
      unawaited(
        queue?.dequeue(entry.id).then<void>((_) {}, onError: (Object _) {}) ??
            Future<void>.value(),
      );
    }
    if (lost.isNotEmpty) {
      _notice(
        Strings.of(context).roomAttachLost(lost.join(', ')),
        kind: HermesNoticeKind.warning,
      );
    }
  }

  void _onQueueReleased() {
    if (mounted) unawaited(_restoreQueue());
  }

  /// Delivers queued messages one at a time, oldest first. Keeps running
  /// after the screen closes so nothing already sent is dropped.
  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (true) {
        final message = _outbox.where((m) => !m.failed).firstOrNull;
        if (message == null) return;
        final id = message.attempt.clientEventId;
        final outcome = Completer<bool>();
        _inFlightSends[id] = outcome.future;
        try {
          final HostedGroupWorkspaceReadback result;
          try {
            result = await _deliver(message);
            outcome.complete(true);
          } catch (_) {
            outcome.complete(false);
            rethrow;
          } finally {
            if (identical(_inFlightSends[id], outcome.future)) {
              _inFlightSends.remove(id);
            }
          }
          // The acknowledged send never waits on draft storage.
          unawaited(
            widget.drafts
                    ?.clear(preparedId: message.attempt.clientEventId)
                    .then<void>((_) {}, onError: (Object _) {}) ??
                Future<void>.value(),
          );
          _retireQueued(message);
          _outboxVersion++;
          if (!mounted) continue;
          _apply(result);
          _poller.setVisible(true);
        } catch (_) {
          // Later messages never overtake one that did not go out.
          final from = _outbox.indexOf(message);
          for (final m in _outbox.skip(from < 0 ? 0 : from)) {
            m.failed = true;
            if (!mounted) _abandonQueued(m);
          }
          _outboxVersion++;
          if (mounted) setState(() {});
        }
      }
    } finally {
      _draining = false;
    }
  }

  /// [message] left the outbox: the private copies of its files are
  /// deleted unless a stored draft still names them.
  void _releaseFiles(_OutgoingMessage message) {
    final owner = message.owner;
    if (owner == null) return;
    message.owner = null;
    final store = widget.drafts;
    Future<void> retire(List<AttachmentDraft> files) async {
      if (store != null) return store.retire(files);
      for (final file in files) {
        await AttachmentUploader.deletePrivateDraftCopy(file);
      }
    }

    final released = AttachmentOwnershipCoordinator.releaseProducer(
      owner,
      retire,
    );
    unawaited(released.then<void>((_) {}, onError: (Object _) {}));
  }

  Future<HostedGroupWorkspaceReadback> _deliver(
    _OutgoingMessage message,
  ) async {
    // Never on its way before its durable record settled.
    await message.persisted;
    final store = widget.fileStore;
    if (message.attachments.isNotEmpty && store != null && !_storeMissing) {
      // Receipts kept from an earlier attempt may have expired on the
      // server by now (it drops an upload no message committed).
      final reused = message.uploaded.isNotEmpty;
      final manifest = await _uploadToStore(store, message);
      if (manifest != null) {
        try {
          return await store.send(
            _room,
            text: message.text,
            attachments: manifest,
            attempt: message.attempt,
          );
        } on TuiGatewayRpcError {
          // The server answered and refused. With receipts of this very
          // attempt that is final for now; kept ones are uploaded again
          // (same upload ids, so a row that still exists is not copied)
          // and the send is tried once more.
          message.uploaded.clear();
          if (!reused) rethrow;
          final fresh = await _uploadToStore(store, message);
          if (fresh == null) rethrow;
          try {
            return await store.send(
              _room,
              text: message.text,
              attachments: fresh,
              attempt: message.attempt,
            );
          } on TuiGatewayRpcError {
            message.uploaded.clear();
            rethrow;
          }
        }
      }
      // No `groups.attachment.upload` on this server after all: the
      // Dashboard path, where its gate allows it.
    }
    // The Dashboard path's own gate, on the first attempt and on every
    // retry: a staged path is unreadable for a member on another gateway.
    if (message.attachments.isNotEmpty &&
        _dashboardBlock == RoomAttachBlock.crossGateway) {
      if (mounted) {
        _notice(
          Strings.of(context).roomAttachCrossGateway,
          kind: HermesNoticeKind.warning,
        );
      }
      throw StateError('attachment upload failed');
    }
    final refs = <RoomAttachmentRef>[];
    for (final draft in message.attachments) {
      // Uploaded once per message: a retry reuses the path it got.
      final path =
          message.dashboardPaths[draft.localId] ??
          await widget.uploader?.upload(draft);
      if (path == null) {
        if (mounted) _notice(Strings.of(context).roomAttachFailed(draft.name));
        throw StateError('attachment upload failed');
      }
      message.dashboardPaths[draft.localId] = path;
      refs.add(RoomAttachmentRef(name: draft.name, path: path));
    }
    return widget.gateway.send(
      _room,
      text: appendRoomAttachmentSuffix(message.text, refs),
      attempt: message.attempt,
    );
  }

  /// Keeps the files of [message] in the room's own store, in order, and
  /// returns their manifest. A file is uploaded once per message: a retry
  /// sends only what has no receipt yet, and the upload id is the file's
  /// stable draft id, so the server answers a repeated upload (a lost
  /// reply, a restart) with the same stored row. Null when the server has
  /// no `groups.attachment.upload` (-32601).
  Future<List<HostedGroupAttachment>?> _uploadToStore(
    RoomFileStore store,
    _OutgoingMessage message,
  ) async {
    for (final draft in message.attachments) {
      if (message.uploaded.containsKey(draft.localId)) continue;
      final mime = draft.mimeType.trim().isEmpty
          ? 'application/octet-stream'
          : draft.mimeType.trim().toLowerCase();
      try {
        final bytes = await File(draft.localPath).readAsBytes();
        message.uploaded[draft.localId] = await store.upload(
          _room,
          uploadId: draft.localId,
          kind: roomStoreKind(mime),
          name: draft.name,
          mime: mime,
          bytes: bytes,
        );
      } catch (error) {
        if (error is TuiGatewayRpcError && error.code == -32601) {
          _storeMissing = true;
          message.uploaded.clear();
          if (mounted) setState(() {});
          return null;
        }
        // Never sent without its file: the message stays failed.
        if (mounted) _notice(Strings.of(context).roomAttachFailed(draft.name));
        rethrow;
      }
    }
    return [
      for (final draft in message.attachments) message.uploaded[draft.localId]!,
    ];
  }

  /// Local bubbles still to show: an attempt whose durable event is already
  /// in the log (e.g. a refresh saw it first) is shown once, from the log.
  List<_OutgoingMessage> _visibleOutbox() {
    if (_outbox.isEmpty) return const [];
    final published = {for (final e in _events) e.eventId};
    return [
      for (final m in _outbox)
        if (!published.contains(m.attempt.durableEventId)) m,
    ];
  }

  Future<void> _pick(AttachmentSourceChoice source) async {
    if (_pickerOpen || _attachBlock != RoomAttachBlock.none) return;
    _pickerOpen = true;
    try {
      final picked = <({String? path, String name, AttachmentType type})>[];
      final blocked = <String>[];
      switch (source) {
        case AttachmentSourceChoice.camera:
        case AttachmentSourceChoice.photos:
          final picker = ImagePicker();
          final files = source == AttachmentSourceChoice.camera
              ? [
                  ?await picker.pickImage(
                    source: ImageSource.camera,
                    imageQuality: 82,
                    maxWidth: 2048,
                    maxHeight: 2048,
                  ),
                ]
              : await picker.pickMultiImage(imageQuality: 90);
          for (final f in files) {
            picked.add((
              path: f.path,
              name: f.name,
              type: AttachmentType.image,
            ));
          }
        case AttachmentSourceChoice.files:
          final result = await FilePicker.platform.pickFiles(
            allowMultiple: true,
          );
          for (final f in result?.files ?? const <PlatformFile>[]) {
            if (!AttachmentUploader.isAllowedDocumentName(f.name)) {
              blocked.add(f.name);
              continue;
            }
            picked.add((
              path: f.path,
              name: f.name,
              type: AttachmentType.document,
            ));
          }
      }
      // Same caps as the main chat (8 MB per file, 24 MB per message), but
      // every room file is uploaded, never embedded as text: a large .html
      // or .md must not hit the 256 KB inline-text cap and vanish. The
      // room's own store has its own caps (15 MB per file, 25 MB and 8
      // files per message).
      final store = _storeUploads;
      final itemLimit = store
          ? HostedGroupAttachment.maxBytes
          : AttachmentUploader.maxBytes;
      var batchBytes = _attachments.fold<int>(0, (sum, a) => sum + a.sizeBytes);
      var count = _attachments.length;
      int? tooBig;
      var batchFull = false;
      var countFull = false;
      var unreadable = false;
      for (final f in picked) {
        final path = f.path;
        int size;
        try {
          size = path == null ? 0 : await File(path).length();
        } catch (_) {
          size = 0;
        }
        if (store && count >= HostedGroupAttachment.maxPerMessage) {
          countFull = true;
          continue;
        }
        final violation = store
            ? roomStoreLimitViolation(
                sizeBytes: size,
                currentBatchBytes: batchBytes,
              )
            : pendingAttachmentLimitViolation(
                sizeBytes: size,
                itemLimit: AttachmentUploader.maxBytes,
                currentBatchBytes: batchBytes,
              );
        switch (violation) {
          case PendingAttachmentLimitViolation.invalid:
            unreadable = true;
            continue;
          case PendingAttachmentLimitViolation.item:
            tooBig = itemLimit;
            continue;
          case PendingAttachmentLimitViolation.batch:
            batchFull = true;
            continue;
          case null:
            break;
        }
        final draft = await AttachmentUploader.materializeForDraft(
          AttachmentDraft(
            localId: const Uuid().v4(),
            type: f.type,
            name: f.name,
            mimeType: _mime(f.name, f.type),
            sizeBytes: size,
            localPath: path!,
          ),
          itemLimit: itemLimit,
        );
        if (draft == null) {
          unreadable = true;
          continue;
        }
        if (!mounted) {
          await AttachmentUploader.deletePrivateDraftCopy(draft);
          continue;
        }
        batchBytes += draft.sizeBytes;
        count++;
        setState(() => _attachments.add(draft));
        _onComposerChanged();
      }
      if (!mounted) return;
      final s = Strings.of(context);
      if (blocked.isNotEmpty) {
        _notice(
          s.roomAttachTypeBlocked(blocked.join(', ')),
          kind: HermesNoticeKind.warning,
        );
      } else if (tooBig != null) {
        _notice(
          s.chaFileTooBig(_megabytes(tooBig, store: store)),
          kind: HermesNoticeKind.warning,
        );
      } else if (batchFull) {
        _notice(
          s.chaAttachmentBatchTooBig(
            _megabytes(
              store
                  ? HostedGroupAttachment.maxMessageBytes
                  : AttachmentUploader.maxBatchBytes,
              store: store,
            ),
          ),
          kind: HermesNoticeKind.warning,
        );
      } else if (countFull) {
        _notice(
          s.roomFilesCountLimit(HostedGroupAttachment.maxPerMessage),
          kind: HermesNoticeKind.warning,
        );
      } else if (unreadable) {
        _notice(s.chaAttachmentPreparationFailed);
      }
    } catch (_) {
      if (mounted) _notice(Strings.of(context).roomActionFailed);
    } finally {
      _pickerOpen = false;
    }
  }

  /// Pastes from the keyboard are serialized so two quick pastes cannot
  /// both pass the batch limits checked against the same strip.
  Future<void> _insertKeyboardContent(KeyboardInsertedContent content) {
    final run = _pasteTail.then((_) => _insertKeyboardContentNow(content));
    _pasteTail = run.catchError((Object _) {});
    return run;
  }

  Future<void> _insertKeyboardContentNow(
    KeyboardInsertedContent content,
  ) async {
    if (!mounted) return;
    final s = Strings.of(context);
    switch (_attachBlock) {
      case RoomAttachBlock.none:
        break;
      case RoomAttachBlock.crossGateway:
        _notice(s.roomAttachCrossGateway, kind: HermesNoticeKind.warning);
        return;
      case RoomAttachBlock.noUploader:
      case RoomAttachBlock.readOnly:
        _notice(s.roomAttachUnavailable, kind: HermesNoticeKind.warning);
        return;
    }
    if (_storeUploads &&
        _attachments.length >= HostedGroupAttachment.maxPerMessage) {
      _notice(
        s.roomFilesCountLimit(HostedGroupAttachment.maxPerMessage),
        kind: HermesNoticeKind.warning,
      );
      return;
    }
    if (composerPasteRejection(content, pending: _attachments) != null ||
        _storeRefuses(content.data?.length ?? 0)) {
      _notice(s.chaAttachmentPreparationFailed);
      return;
    }
    try {
      final draft = await stageComposerPastedImage(
        content,
        materialize: AttachmentUploader.materializeForDraft,
      );
      if (draft == null) {
        if (mounted) _notice(s.chaAttachmentPreparationFailed);
        return;
      }
      if (!mounted) {
        await AttachmentUploader.deletePrivateDraftCopy(draft);
        return;
      }
      setState(() => _attachments.add(draft));
      _onComposerChanged();
    } catch (_) {
      if (mounted) _notice(s.chaAttachmentPreparationFailed);
    }
  }

  /// Whether a pasted file of [size] bytes breaks the room store's limits.
  bool _storeRefuses(int size) {
    if (!_storeUploads) return false;
    final batch = _attachments.fold<int>(0, (sum, a) => sum + a.sizeBytes);
    final violation = roomStoreLimitViolation(
      sizeBytes: size,
      currentBatchBytes: batch,
    );
    return violation != null;
  }

  static String _mime(String name, AttachmentType type) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    return switch (ext) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'heic' => 'image/heic',
      'pdf' => 'application/pdf',
      'txt' || 'md' => 'text/plain',
      'json' => 'application/json',
      _ =>
        type == AttachmentType.image
            ? 'image/jpeg'
            : 'application/octet-stream',
    };
  }

  /// Targets [threadId] with the next send. Only an explicit reply action
  /// ([focus]) opens the keyboard; the small reply icon beside every message
  /// sits where a scroll is stopped, so it only shows the thread banner and
  /// the user taps the composer to type.
  void _setThread(
    String? threadId, {
    bool focus = false,
    ({String eventId, String label})? replyTarget,
  }) {
    final parked = _threadDrafts;
    if (parked != null && threadId != _threadId) {
      unawaited(
        _moveBox(parked, threadId, focus: focus, replyTarget: replyTarget),
      );
      return;
    }
    setState(() {
      _threadId = threadId;
      _replyTarget = threadId == null ? null : replyTarget;
    });
    _draftDirty = true;
    _flushDraft();
    if (threadId != null && focus) _focus.requestFocus();
  }

  /// The store's per-thread slots, when it keeps them and nothing holds
  /// the composer's slot (a send waiting for the server's answer).
  RoomThreadDraftStore? get _threadDrafts {
    final store = widget.drafts;
    return store is RoomThreadDraftStore && _heldDraft == null
        ? store as RoomThreadDraftStore
        : null;
  }

  Future<String> _parkedFor(RoomThreadDraftStore store, String? place) async {
    final known = _parked[place];
    if (known != null) return known;
    try {
      return _parked[place] = await store.loadParked(place);
    } catch (_) {
      return '';
    }
  }

  /// Moves the composer to [next] (null: the room) keeping each place's
  /// words (ccode `roomLocal.ts::withReply`): what is typed here goes along
  /// when [next] has nothing parked, else it is parked here and [next]'s
  /// words come back.
  Future<void> _moveBox(
    RoomThreadDraftStore store,
    String? next, {
    bool focus = false,
    ({String eventId, String label})? replyTarget,
  }) async {
    final from = _threadId;
    final there = await _parkedFor(store, next);
    // Normally empty: the box pulled them when it arrived. The box can also
    // arrive without a move (the restored draft, a held send, a taken-back
    // message): what is parked there is kept, never overwritten.
    final stale = await _parkedFor(store, from);
    if (!mounted || _threadId != from) return;
    final move = roomBoxMove(here: _composer.text, there: there);
    var parkedHere = move.parkedHere;
    if (stale.trim().isNotEmpty && stale != parkedHere) {
      parkedHere = parkedHere.trim().isEmpty ? stale : '$stale\n$parkedHere';
    }
    _parked[from] = parkedHere;
    _parked[next] = '';
    unawaited(
      store
          .saveParked(from, parkedHere)
          .then<void>((_) {}, onError: (Object _) {}),
    );
    if (there.isNotEmpty) {
      unawaited(
        store.saveParked(next, '').then<void>((_) {}, onError: (Object _) {}),
      );
    }
    _restoringDraft = true;
    if (_composer.text != move.box) {
      _composer.value = TextEditingValue(
        text: move.box,
        selection: TextSelection.collapsed(offset: move.box.length),
      );
    }
    _restoringDraft = false;
    setState(() {
      _threadId = next;
      _replyTarget = next == null ? null : replyTarget;
    });
    _draftDirty = true;
    _flushDraft();
    if (next != null && focus) _focus.requestFocus();
  }

  void _replyInThread(RoomMessageEntry entry) {
    final thread = entry.event.threadId;
    final parked = _threadDrafts;
    if (parked != null && thread != _threadId) {
      // The box moves first (it may bring the thread's own words back);
      // the @mention goes in front of what it then shows.
      final target = _replyTargetFor(entry);
      unawaited(
        _moveBox(parked, thread, focus: true, replyTarget: target).then((_) {
          if (mounted && _threadId == thread) _mentionReplied(entry);
        }),
      );
      return;
    }
    _mentionReplied(entry);
    _setThread(thread, focus: true, replyTarget: _replyTargetFor(entry));
  }

  /// Puts `@handle ` of the member [entry] came from in front of the
  /// composer, once.
  void _mentionReplied(RoomMessageEntry entry) {
    final member = entry.member;
    if (!entry.isUser &&
        member != null &&
        _room.members.any((current) => current.memberId == member.memberId)) {
      final handle = member.handle;
      final duplicate = RegExp(
        '(^|[^A-Za-z0-9._:-])@${RegExp.escape(handle)}'
        r'(?=$|[^A-Za-z0-9._:-])',
        caseSensitive: false,
      ).hasMatch(_composer.text);
      if (!duplicate) {
        final prefix = '@$handle ';
        _composer.value = TextEditingValue(
          text: '$prefix${_composer.text}',
          selection: TextSelection.collapsed(offset: prefix.length),
        );
      }
    }
  }

  ({String eventId, String label}) _replyTargetFor(RoomMessageEntry entry) {
    final member = entry.member;
    final s = Strings.of(context);
    final speaker = entry.isUser
        ? s.roomYou
        : roomSpeakerName(
            member,
            entry.event.actor,
            member == null ? null : widget.profileFor(member),
          );
    final preview = plainPreview(
      entry.body.text.length > 400
          ? String.fromCharCodes(entry.body.text.runes.take(400))
          : entry.body.text,
      maxChars: 60,
    );
    return (
      eventId: entry.event.eventId,
      label: preview.isEmpty ? speaker : '$speaker: $preview',
    );
  }

  void _insertMention(String handle) {
    final value = _composer.value;
    final text = value.text;
    final cursor = value.selection.isValid
        ? value.selection.baseOffset
        : text.length;
    final before = text.substring(0, cursor);
    final at = before.lastIndexOf('@');
    final replaceFrom = _mentionQuery() != null && at >= 0 ? at : cursor;
    final prefix = text.substring(0, replaceFrom);
    final spacer =
        prefix.isEmpty || prefix.endsWith(' ') || prefix.endsWith('\n')
        ? ''
        : ' ';
    final inserted = '$spacer@$handle ';
    final next = '$prefix$inserted${text.substring(cursor)}';
    _composer.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(
        offset: prefix.length + inserted.length,
      ),
    );
    _focus.requestFocus();
  }

  String? _mentionQuery() {
    final value = _composer.value;
    if (!value.selection.isValid || !value.selection.isCollapsed) return null;
    final cursor = value.selection.baseOffset;
    if (cursor < 0 || cursor > value.text.length) return null;
    final match = RegExp(
      r'(^|\s)@([A-Za-z0-9._:-]*)$',
    ).firstMatch(value.text.substring(0, cursor));
    return match?.group(2);
  }

  // ── Overflow ─────────────────────────────────────────────────────────

  Future<void> _openActivity() => showRoomActivitySheet(
    context,
    events: _events,
    members: _room.members,
    profileFor: widget.profileFor,
    avatarCache: widget.avatarCache,
  );

  Future<void> _openMembers() => showRoomMembersSheet(
    context,
    room: _room,
    unavailable: roomUnavailableMembers(_events),
    round: deriveRoomRound(
      events: _events,
      members: _room.members,
      driverStatus: _driver,
      now: _now,
    ),
    profileFor: widget.profileFor,
    avatarCache: widget.avatarCache,
    onOpenMember: widget.onOpenMember,
  );

  Future<void> _compressMemberHistory(HostedGroupMember member) async {
    final compressor = widget.memberCompressor;
    if (compressor == null ||
        !widget.capabilities.canCompressMembers ||
        _compressing ||
        (_driver?.working ?? false) ||
        (_driver?.running ?? false)) {
      return;
    }
    setState(() => _compressing = true);
    try {
      final result = await compressor.compress(_room, member);
      if (!mounted) return;
      final s = Strings.of(context);
      switch (result.kind) {
        case RoomMemberCompressionKind.pending:
          _notice(s.roomCompressPending, kind: HermesNoticeKind.info);
        case RoomMemberCompressionKind.nothing:
          _notice(
            result.detail ?? s.roomCompressNothing,
            kind: HermesNoticeKind.info,
          );
        case RoomMemberCompressionKind.compressed:
          _notice(
            s.roomCompressSuccess(result.detail ?? ''),
            kind: HermesNoticeKind.success,
          );
      }
    } on TuiGatewayRpcError catch (error) {
      if (!mounted) return;
      final s = Strings.of(context);
      if (error.code == 4009) {
        _notice(
          s.roomCompressBusy(member.handle),
          kind: HermesNoticeKind.warning,
        );
      } else if (error.code == 4007) {
        _notice(s.roomCompressNothing, kind: HermesNoticeKind.info);
      } else {
        _notice(s.roomActionFailed);
      }
    } catch (_) {
      if (mounted) _notice(Strings.of(context).roomActionFailed);
    } finally {
      if (mounted) setState(() => _compressing = false);
    }
  }

  Future<void> _openThread(String threadId) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _RoomThreadPage(
        messages: roomThreadMessages(_events, threadId),
        replies: roomThreads(_events)
            .where((thread) => thread.threadId == threadId)
            .map((thread) => thread.messages - 1)
            .firstOrNull,
        members: _room.members,
        profileFor: widget.profileFor,
        avatarCache: widget.avatarCache,
        attachmentActions: widget.attachmentActions,
        canReply: widget.capabilities.canSend,
        mentionHandles: _openableHandles(),
        onMention: _openMention,
        onReply: () {
          Navigator.of(context).pop();
          _setThread(threadId, focus: true);
        },
      ),
    ),
  );

  /// The room menu is showing (tints the notch).
  bool _menuOpen = false;

  Future<void> _openMenu() async {
    if (_menuOpen) return;
    setState(() => _menuOpen = true);
    final RoomMenuAction? action;
    try {
      action = await _showMenu();
    } finally {
      if (mounted) setState(() => _menuOpen = false);
    }
    await _runMenuAction(action);
  }

  Future<RoomMenuAction?> _showMenu() => showRoomOverflowMenu(
    context,
    memberCount: _room.members.length,
    threadCount: roomThreads(_events).length,
    fileCount: roomFiles(_events).length,
    notifications: _notifications,
    canStop: widget.capabilities.canStop,
    canDisband: widget.capabilities.canDisband,
    readOnly: !widget.capabilities.canSend && !widget.capabilities.canRename,
    showTeam:
        widget.gateway is RoomTeamGateway && widget.capabilities.canEditTeam,
  );

  Future<void> _runMenuAction(RoomMenuAction? action) async {
    if (action == null || !mounted) return;
    final s = Strings.of(context);
    switch (action) {
      case RoomMenuAction.members:
        await _openMembers();
      case RoomMenuAction.threads:
        final thread = await showRoomThreadsSheet(
          context,
          events: _events,
          members: _room.members,
        );
        if (thread != null && mounted) await _openThread(thread);
      case RoomMenuAction.files:
        await showRoomFilesSheet(
          context,
          events: _events,
          actions: widget.attachmentActions,
        );
      case RoomMenuAction.activity:
        await _openActivity();
      case RoomMenuAction.notifications:
        final level = await showRoomNotificationsSheet(
          context,
          current: _notifications,
        );
        if (level != null && mounted) {
          setState(() => _notifications = level);
          await widget.prefs.setNotificationLevel(_roomKey, level);
        }
      case RoomMenuAction.settings:
        final name = await showRoomSettingsSheet(
          context,
          name: _room.name,
          canRename: widget.capabilities.canRename,
          room: _room,
          localMembers: [
            for (final member in _room.members)
              if (member.owner.connectionId == _room.authorityGatewayId) member,
          ],
          profileFor: widget.profileFor,
          avatarCache: widget.avatarCache,
          onCompress:
              widget.memberCompressor == null ||
                  !widget.capabilities.canCompressMembers
              ? null
              : _compressMemberHistory,
          compressDisabled:
              _compressing ||
              (_driver?.working ?? false) ||
              (_driver?.running ?? false),
        );
        if (name != null && mounted) {
          try {
            _apply(await widget.gateway.rename(_room, name: name));
          } catch (_) {
            if (mounted) _notice(s.roomActionFailed);
          }
        }
      case RoomMenuAction.team:
        await _openTeam();
      case RoomMenuAction.stop:
        await _stop();
      case RoomMenuAction.disband:
        final ok = await showHermesConfirmDialog(
          context: context,
          title: s.roomDisbandConfirmTitle,
          message: s.roomDisbandConfirmBody,
          confirmLabel: s.roomDisbandConfirm,
          cancelLabel: s.roomCancel,
          destructive: true,
        );
        if (!ok || !mounted) return;
        try {
          final result = await widget.gateway.disband(_room);
          if (!mounted) return;
          if (result.room.disbanded) Navigator.of(context).pop();
        } catch (_) {
          if (mounted) _notice(s.roomActionFailed);
        }
    }
  }

  // ── Quote chip (rp1215) ──────────────────────────────────────────────

  BuildContext? _mountedMessage(String eventId) {
    final list = _transcriptKey.currentContext;
    if (list == null) return null;
    final wanted = ValueKey('room-message-$eventId');
    BuildContext? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget.key == wanted) {
        found = element;
        return;
      }
      element.visitChildElements(visit);
    }

    (list as Element).visitChildElements(visit);
    return found;
  }

  /// Shows the owner message a reply quotes and washes it briefly. The
  /// quoted message is always older than the reply, so a lazy row not built
  /// yet is reached by walking up from here (bounded); when it never shows
  /// up (log page gone) the list goes back where it was.
  Future<void> _openQuote(String eventId) async {
    if (!_transcriptScroll.hasClients) return;
    final position = _transcriptScroll.position;
    final start = position.pixels;
    var target = _mountedMessage(eventId);
    for (var step = 0; target == null && step < 40; step++) {
      // Reverse list: older content is at larger offsets.
      if (position.pixels >= position.maxScrollExtent) break;
      position.jumpTo(
        math.min(
          position.pixels + position.viewportDimension * 0.8,
          position.maxScrollExtent,
        ),
      );
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      target = _mountedMessage(eventId);
    }
    if (target == null) {
      if (position.pixels != start) position.jumpTo(start);
      return;
    }
    if (!target.mounted) return;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    await Scrollable.ensureVisible(
      target,
      alignment: 0.3,
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    _highlightTimer?.cancel();
    setState(() => _highlightedEventId = eventId);
    _highlightTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _highlightedEventId = null);
    });
  }

  // ── Open anchor ──────────────────────────────────────────────────────

  /// The transcript opens at the newest content (reverse list), so whatever
  /// message straddles the list's top edge is cut arbitrarily; when that is
  /// a speaker run's first message its face/name/time header ends up half
  /// hidden under the status line (spec 070). Once, after the first layout,
  /// shift the list just enough to show that header in full.
  void _anchorOnOpen() {
    if (!mounted || _openAnchored || _composerExtent.value == 0) return;
    final list = _transcriptKey.currentContext;
    if (list == null || !_transcriptScroll.hasClients) return;
    _openAnchored = true;
    // Landed on the divider: that position is the one to keep.
    if (_reading != null || _transcriptScroll.landingPending) return;
    final viewport = list.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    // fh1215: the readable top is below the floating header.
    final top = viewport.localToGlobal(Offset.zero).dy + _headerInset;
    double? shift;
    String? straddling;
    void visit(Element element) {
      if (shift != null) return;
      final key = element.widget.key;
      if (key is ValueKey<String> && key.value.startsWith('room-message-')) {
        final box = element.renderObject;
        if (box is RenderBox && box.attached && box.hasSize) {
          final tileTop = box.localToGlobal(Offset.zero).dy;
          final tileBottom = tileTop + box.size.height;
          if (tileTop < top && tileBottom > top) {
            final id = key.value.substring('room-message-'.length);
            straddling = id;
            Element? header;
            void find(Element e) {
              if (header != null) return;
              final k = e.widget.key;
              if (k is ValueKey<String> && k.value == 'room-run-header-$id') {
                header = e;
                return;
              }
              e.visitChildElements(find);
            }

            element.visitChildElements(find);
            // Tile top already includes the run's top padding; aligning the
            // tile (not the bare header) keeps the face's breathing room.
            shift = header == null ? 0 : top - tileTop;
          }
        }
        return;
      }
      element.visitChildElements(visit);
    }

    (list as Element).visitChildElements(visit);
    final delta = shift;
    if (delta == null || delta <= 0) return;
    // The newest row (e.g. a member's typing row, or the answer that just
    // arrived) stays fully on screen: when the shift would push any of it
    // below the list, opening at the live bottom wins (rr1215: a shift that
    // kept only its top edge visible hid the newest answer on open).
    final newestKey = _lastItemKeys.isEmpty ? null : _lastItemKeys.last;
    double? newestBottom;
    void findNewest(Element element) {
      if (newestBottom != null) return;
      final key = element.widget.key;
      if (key is ValueKey<String> && key.value == newestKey) {
        final box = element.renderObject;
        if (box is RenderBox && box.attached && box.hasSize) {
          newestBottom = box.localToGlobal(Offset(0, box.size.height)).dy;
        }
        return;
      }
      element.visitChildElements(findNewest);
    }

    if (newestKey != null) list.visitChildElements(findNewest);
    // The composer (and the notch tab on its top edge) floats over the
    // list's bottom: what is under it is not on screen.
    final bottom =
        viewport.localToGlobal(Offset.zero).dy +
        viewport.size.height -
        _composerExtent.value -
        kChatNotchHeight;
    final newest = newestBottom;
    // Revealing the newest row's own header (a long answer read from its
    // start) is the point of the shift; any other shift must not hide it.
    final newestIsStraddling =
        straddling != null && newestKey == 'msg-$straddling';
    if (!newestIsStraddling &&
        newest != null &&
        newest + delta > bottom + 0.5) {
      return;
    }
    final position = _transcriptScroll.position;
    // Reverse list: a larger offset moves the content down.
    _programmaticScroll = true;
    try {
      position.jumpTo(
        (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    } finally {
      _programmaticScroll = false;
    }
  }

  // ── Build ────────────────────────────────────────────────────────────

  /// fh1215: how the header pill shows [_statusLine]'s last answer: idle
  /// lines stay in the semantics label, the rest ride in the pill.
  FloatingHeaderTone _lineTone = FloatingHeaderTone.idle;

  String _statusLine(Strings s, RoomRoundModel? round) {
    _agoSince = null;
    final driver = _driver;
    _lineTone = FloatingHeaderTone.waiting;
    if (driver != null && driver.approvals.isNotEmpty) {
      return s.roomStatusNeedsApproval;
    }
    if (_prompts.isNotEmpty) {
      return _prompts.any((p) => p is RoomMemberApproval)
          ? s.roomStatusNeedsApproval
          : s.rq1215StatusNeedsAnswer;
    }
    if (driver != null &&
        _visibleRetries.isEmpty &&
        _recoveringRetries.isNotEmpty) {
      // The server is still checking an interrupted reply; it settles or
      // defers it on its own, so this is not a failure (yet).
      _lineTone = FloatingHeaderTone.working;
      return s.roomStatusRecovering;
    }
    if (driver != null &&
        (_visibleRetries.isNotEmpty ||
            (driver.blocked && driver.retries.isEmpty))) {
      // Only offer a retry the card can actually perform; otherwise the
      // strip would promise what "Can't be retried from here" denies.
      return widget.capabilities.canRetry
          ? s.roomStatusBlocked
          : s.roomStatusFailed;
    }
    if (driver?.working ?? false) {
      _lineTone = FloatingHeaderTone.working;
      final working = round?.rows
          .where((r) => r.state == RoomTurnState.working)
          .toList();
      return working != null && working.length == 1
          ? s.roomStatusMemberWorking(
              roomMemberName(working.single.member, null),
            )
          : s.roomStatusWorking;
    }
    // Idle: who is in the room and how the last round ended, in ONE grey
    // line ("4 bots · round finished 5 min ago").
    _lineTone = FloatingHeaderTone.idle;
    final presence = _presenceLine(s);
    if (_showsStopped) return '${s.roomActivityStopLine} · $presence';
    final events = _events;
    if (events.isEmpty) return presence;
    final since = _agoSince = roomEventTime(events.last);
    final ago = roomAgo(s, _now.difference(since));
    if (round != null && !_roundNeedsPanel(round)) {
      return '$presence · ${s.rhdrRoundFinished(ago)}';
    }
    return '$presence · ${s.rhdrLastActivity(ago)}';
  }

  /// "4 bots", or "3 of 4 bots" while the server reports someone
  /// unavailable.
  String _presenceLine(Strings s) {
    final total = _room.members.length;
    final unavailable = roomUnavailableMembers(_events);
    final available = _room.members
        .where((m) => !unavailable.contains(m.memberId))
        .length;
    return available == total
        ? s.rhdrBots(total)
        : s.rhdrBotsAvailable(available, total);
  }

  /// The full round panel is shown only while the round is working or
  /// needs the user (approval, failure with retry); an idle room gets the
  /// compact status line.
  static bool _roundNeedsPanel(RoomRoundModel round) =>
      round.active || round.needsYou > 0 || round.failed > 0;

  /// The header opens what the old status strip opened: the round detail
  /// while there is a round, else the members sheet.
  void _openHeaderDetail(RoomRoundModel? round) {
    if (round != null) {
      _setDetailOpen(!_detailOpen);
      return;
    }
    unawaited(_openMembers());
  }

  void _setDetailOpen(bool open) {
    setState(() => _detailOpen = open);
    _liveTimer?.cancel();
    _liveTimer = null;
    if (!open) {
      if (_live.isNotEmpty) setState(() => _live = const {});
      return;
    }
    if (widget.memberLive == null) return;
    unawaited(_readLive());
    _armLive();
  }

  /// One read every 3 s while the sheet is open; nothing while the room is
  /// idle (a read then costs one cheap `session.active_list` at most).
  void _armLive() {
    _liveTimer?.cancel();
    if (!_detailOpen || widget.memberLive == null) return;
    _liveTimer = (widget.pollTimer ?? Timer.new)(
      const Duration(seconds: 3),
      () {
        unawaited(_readLive().whenComplete(_armLive));
      },
    );
  }

  Future<void> _readLive() async {
    final source = widget.memberLive;
    if (source == null || _liveReading || !mounted) return;
    if (!(_driver?.working ?? false)) {
      if (_live.isNotEmpty) setState(() => _live = const {});
      return;
    }
    _liveReading = true;
    try {
      final live = await source.read(_room);
      if (mounted && _detailOpen) setState(() => _live = live);
    } catch (_) {
      // Live steps are best effort: rows keep the log's state.
    } finally {
      _liveReading = false;
    }
  }

  Widget? _palette(Strings s) {
    final query = _mentionQuery();
    if (query == null || !_focus.hasFocus) return null;
    final lower = query.toLowerCase();
    final colors = Theme.of(context).hermes;
    final members = _room.members
        .where(
          (m) =>
              m.handle.toLowerCase().startsWith(lower) ||
              (m.displayName?.toLowerCase().startsWith(lower) ?? false),
        )
        .toList();
    final broadcasts = [
      for (final h in const ['all', 'everyone'])
        if (h.startsWith(lower)) h,
    ];
    if (members.isEmpty && broadcasts.isEmpty) return null;
    final chrome = HermesChrome.of(colors);
    return Container(
      key: const ValueKey('room-mention-palette'),
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      constraints: const BoxConstraints(maxHeight: 240),
      // Como la paleta de menciones del chat: línea y sombra del chrome
      // (ninguna en sólido, L3b).
      decoration: BoxDecoration(
        color: colors.surfaceVariant,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: chrome.line),
        boxShadow: chrome.shadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 6),
          children: [
            for (final member in members)
              HermesListRow(
                key: ValueKey('room-mention-${member.handle}'),
                leading: RoomMemberFace(
                  member: member,
                  fallbackName: member.handle,
                  profile: widget.profileFor(member),
                  avatarCache: widget.avatarCache,
                  size: 26,
                ),
                title: '@${member.handle}',
                subtitle: member.displayName,
                onTap: () => _insertMention(member.handle),
              ),
            for (final handle in broadcasts)
              HermesListRow(
                key: ValueKey('room-mention-$handle'),
                icon: HIcons.groups_outlined,
                title: '@$handle',
                onTap: () => _insertMention(handle),
              ),
          ],
        ),
      ),
    );
  }

  Widget _threadBanner(Strings s) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Container(
          key: const ValueKey('room-thread-banner'),
          padding: const EdgeInsetsDirectional.fromSTEB(10, 2, 2, 2),
          decoration: BoxDecoration(
            color: colors.accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(HIcons.reply_rounded, size: 14, color: colors.accentText),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  switch (_replyTarget) {
                    final target? => s.rr1215ReplyingTo(target.label),
                    null => s.roomReplyingInThread,
                  },
                  key: const ValueKey('room-thread-banner-text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.accentText,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('room-thread-leave'),
                tooltip: s.roomLeaveThread,
                visualDensity: VisualDensity.compact,
                iconSize: 14,
                onPressed: () => _setThread(null),
                icon: Icon(HIcons.close_rounded, color: colors.accentText),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The calm "reconnecting" line under the transcript: neutral color, a
  /// small spinner while polls keep retrying and a retry that reads now.
  /// It never touches the composer.
  Widget _staleStatus(Strings s, HermesThemeColors colors) {
    return Padding(
      key: const ValueKey('room-refresh-stale'),
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
      child: Row(
        children: [
          SizedBox.square(
            dimension: 10,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              s.roomRefreshStale,
              maxLines: 2,
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ),
          TextButton(
            key: const ValueKey('room-refresh-retry'),
            onPressed: () => unawaited(refresh()),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle: const TextStyle(fontSize: 12),
            ),
            child: Text(s.commonRetry),
          ),
        ],
      ),
    );
  }

  Widget _composerArea(Strings s) {
    final colors = Theme.of(context).hermes;
    if (!widget.capabilities.canSend) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 10, 24, 14),
          child: Text(
            s.roomCannotSend,
            key: const ValueKey('room-cannot-send'),
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
        ),
      );
    }
    final block = _attachBlock;
    final dictation = widget.dictation;
    final hasContent =
        _composer.text.trim().isNotEmpty || _attachments.isNotEmpty;
    final unknownMention = firstUnknownRoomMention(_composer.text, [
      for (final member in _room.members) member.handle,
    ]);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_threadId != null) _threadBanner(s),
        if (unknownMention != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 2, 24, 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                s.roomUnknownMention(unknownMention),
                key: const ValueKey('room-unknown-mention'),
                style: TextStyle(fontSize: 11, color: colors.textSecondary),
              ),
            ),
          ),
        if (block == RoomAttachBlock.crossGateway ||
            block == RoomAttachBlock.noUploader)
          const SizedBox.shrink(),
        ConsoleComposer(
          key: const ValueKey('room-composer'),
          // The notch tab sits right on the composer's top edge.
          topPadding: 0,
          controller: _composer,
          focusNode: _focus,
          showBotModeToggle: false,
          hintText: s.roomComposerHint,
          onSend: (text, drafts) => _send(text, List.of(drafts)),
          onAttach: (source) {
            if (block == RoomAttachBlock.none) {
              unawaited(_pick(source));
            }
          },
          attachEnabled: block == RoomAttachBlock.none,
          // Keyboard images (Gboard, clipboard screenshots) join the same
          // strip as the `+` picks, with the main composer's limits.
          onContentInserted: (content) =>
              unawaited(_insertKeyboardContent(content)),
          attachments: _attachments,
          onRemoveAttachment: (id) {
            setState(() => _attachments.removeWhere((a) => a.localId == id));
            _onComposerChanged();
          },
          sendEnabled: hasContent,
          palette: _palette(s),
          reduceMotion: MediaQuery.maybeDisableAnimationsOf(context) ?? false,
          dictation: dictation == null
              ? null
              : ConsoleComposerDictation(
                  recording: dictation.recording,
                  transcribing: dictation.transcribing,
                  level: dictation.level,
                  partial: dictation.partial,
                  cancelEnabled: !dictation.transcribing,
                  sendEnabled: false,
                  onStart: () => unawaited(
                    dictation.start(
                      currentText: _composer.text,
                      onText: (text) {
                        _composer.value = TextEditingValue(
                          text: text,
                          selection: TextSelection.collapsed(
                            offset: text.length,
                          ),
                        );
                      },
                      onFailure: (_) => _notice(s.roomActionFailed),
                    ),
                  ),
                  onStop: () => unawaited(dictation.stop()),
                  onCancel: () => unawaited(dictation.cancel()),
                  onSend: () => unawaited(dictation.stop()),
                ),
        ),
        if (block == RoomAttachBlock.crossGateway ||
            block == RoomAttachBlock.noUploader)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 6),
            child: Text(
              block == RoomAttachBlock.crossGateway
                  ? s.roomAttachCrossGateway
                  : s.roomAttachUnavailable,
              key: const ValueKey('room-attach-disabled-reason'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: colors.textTertiary),
            ),
          ),
      ],
    );
  }

  List<Widget> _promptCards() {
    final s = Strings.of(context);
    final canAnswer = widget.capabilities.canAnswerPrompts;
    final cards = <Widget>[];
    for (final prompt in _prompts) {
      final member = roomMemberById(prompt.memberId, _room.members);
      final profile = member == null ? null : widget.profileFor(member);
      final busy = _promptBusy.contains(prompt.key);
      switch (prompt) {
        case RoomMemberClarify():
          cards.add(
            RoomMemberClarifyCard(
              key: ValueKey('room-inline-${prompt.key}'),
              prompt: prompt,
              member: member,
              profile: profile,
              busy: busy,
              onAnswer: canAnswer
                  ? (answer) => unawaited(
                      _answerPrompt(
                        prompt,
                        (source) => source.answerClarify(prompt, answer),
                        failure: s.rq1215AnswerFailed,
                      ),
                    )
                  : null,
            ),
          );
        case RoomMemberApproval():
          cards.add(
            RoomApprovalCard(
              key: ValueKey('room-inline-${prompt.key}'),
              action: prompt.toDisplayAction(),
              member: member,
              profile: profile,
              busy: busy,
              onChoice: canAnswer
                  ? (choice) => unawaited(
                      _answerPrompt(
                        prompt,
                        (source) => source.answerApproval(prompt, choice),
                        failure: s.rq1215AnswerFailed,
                      ),
                    )
                  : null,
            ),
          );
        case RoomMemberWaitingUnreachable():
          if (member == null) continue;
          final open = widget.onOpenMemberChat;
          cards.add(
            RoomMemberWaitingBanner(
              key: ValueKey('room-inline-${prompt.key}'),
              member: member,
              profile: profile,
              busy: busy,
              onOpenChat: open == null
                  ? null
                  : () => open(member, prompt.storedSessionId),
              onCancelWait: canAnswer
                  ? () => unawaited(_cancelWait(prompt))
                  : null,
            ),
          );
      }
    }
    return cards;
  }

  List<Widget> _stallCards() {
    final stall = _stall;
    final member = stall == null
        ? null
        : roomMemberById(stall.memberId, _room.members);
    if (stall == null || member == null) return const [];
    return [
      RoomMemberStallBanner(
        key: ValueKey('room-inline-${stall.key}'),
        member: member,
        profile: widget.profileFor(member),
        busy: _resuming,
        onResume: widget.capabilities.canAnswerPrompts
            ? () => unawaited(_resumeStall(stall))
            : null,
      ),
    ];
  }

  /// Approvals waiting on the user, for the top of the Activity sheet:
  /// the driver's and those read from members' own sessions.
  List<Widget> _sheetApprovals() => [
    for (final card in _promptCards())
      if (card is RoomApprovalCard)
        KeyedSubtree(
          key: ValueKey('room-round-approval-${card.action.requestId}'),
          child: card,
        ),
    for (final action in _driver?.approvals ?? const <RoomApprovalAction>[])
      KeyedSubtree(
        key: ValueKey('room-round-approval-${action.requestId}'),
        child: RoomApprovalCard(
          action: action,
          member: roomMemberById(action.memberId, _room.members),
          profile: () {
            final m = roomMemberById(action.memberId, _room.members);
            return m == null ? null : widget.profileFor(m);
          }(),
          busy: _answering.contains(action.requestId),
          onChoice: widget.capabilities.canApprove
              ? (choice) => unawaited(_approve(action, choice))
              : null,
        ),
      ),
  ];

  List<Widget> _inlineCards() {
    final driver = _driver;
    if (driver == null) return [..._promptCards(), ..._stallCards()];
    return [
      ..._promptCards(),
      ..._stallCards(),
      ..._recoveryCards(),
      for (final action in driver.approvals)
        RoomApprovalCard(
          key: ValueKey('room-inline-approval-${action.requestId}'),
          action: action,
          member: roomMemberById(action.memberId, _room.members),
          profile: () {
            final m = roomMemberById(action.memberId, _room.members);
            return m == null ? null : widget.profileFor(m);
          }(),
          busy: _answering.contains(action.requestId),
          onChoice: widget.capabilities.canApprove
              ? (choice) => unawaited(_approve(action, choice))
              : null,
        ),
      // Until local state is read, a dismissed card must not flash back.
      if (_localLoaded)
        for (final retry in _visibleRetries)
          RoomRetryCard(
            key: ValueKey('room-inline-retry-${retry.taskId}'),
            taskId: retry.taskId,
            member: _memberForTask(retry.taskId),
            profile: switch (_memberForTask(retry.taskId)) {
              final m? => widget.profileFor(m),
              null => null,
            },
            busy: _retrying.contains(retry.taskId),
            onRetry: widget.capabilities.canRetry
                ? () => unawaited(_retry(retry.taskId))
                : null,
            onDismiss: () => _dismissTask(retry.taskId),
          ),
    ];
  }

  /// The round as the user sees it: a failure they dismissed no longer
  /// raises the alarm (it reads as "no reply"), and a room kept "active"
  /// only by dismissed retries is idle.
  RoomRoundModel? _visibleRound(RoomRoundModel? round) {
    if (round == null || _dismissedTasks.isEmpty) return round;
    var changed = false;
    final rows = [
      for (final r in round.rows)
        if (r.state == RoomTurnState.failed &&
            r.taskId != null &&
            _dismissedTasks.contains(r.taskId))
          () {
            changed = true;
            return RoomRoundRow(
              member: r.member,
              state: RoomTurnState.noReply,
              since: r.since,
              taskId: r.taskId,
              prompt: r.prompt,
              reasonCode: r.reasonCode,
            );
          }()
        else
          r,
    ];
    final driver = _driver;
    final active =
        round.active &&
        ((driver?.working ?? false) ||
            (driver?.approvals.isNotEmpty ?? false) ||
            _prompts.isNotEmpty ||
            _visibleRetries.isNotEmpty ||
            rows.any(
              (r) =>
                  r.state == RoomTurnState.working ||
                  r.state == RoomTurnState.needsYou,
            ));
    if (!changed && active == round.active) return round;
    return RoomRoundModel(
      discussionId: round.discussionId,
      round: round.round,
      rows: List.unmodifiable(rows),
      working: round.working,
      queued: round.queued,
      active: active,
      total: round.total,
      startedAt: round.startedAt,
      endedAt: round.endedAt,
      previous: round.previous,
    );
  }

  // ── Reading anchor ───────────────────────────────────────────────────

  bool get _atBottom {
    if (!_transcriptScroll.hasClients) return true;
    final p = _transcriptScroll.position;
    return p.pixels <= p.minScrollExtent + 0.5;
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (_programmaticScroll) return false;
    if (n is ScrollUpdateNotification && _reading == null && !_atBottom) {
      // The reader left the bottom (drag or fling): keep the boundary at
      // the newest history row. While following it already is, so nothing
      // moves now; from here on new content grows below it.
      _startReading();
    } else if (n is ScrollEndNotification && _reading != null && _atBottom) {
      _unfreeze();
    }
    return false;
  }

  /// Key of the newest history row in the last built transcript.
  String? _lastHistoryKey;

  /// Newest log seq that transcript was built from. A read can land (and
  /// move [_log] on) before the next build: reading that starts in that
  /// frame takes its ceiling from what is on screen, so the rows it has
  /// not built yet count as new under the pill instead of as seen.
  int _builtThroughSeq = 0;

  void _startReading() {
    final boundary = _lastHistoryKey;
    if (boundary == null) return;
    _reading = (boundary: boundary, ceiling: _builtThroughSeq);
  }

  void _unfreeze() {
    if (_reading == null) return;
    // At the bottom edge: the controller pins the merged list to its new
    // bottom inside the same layout, so nothing visibly moves.
    setState(() => _reading = null);
  }

  void _toBottom() {
    if (!_transcriptScroll.hasClients) {
      _reading = null;
      return;
    }
    final p = _transcriptScroll.position;
    if (_reading == null) {
      if (p.pixels != p.minScrollExtent) p.jumpTo(p.minScrollExtent);
      return;
    }
    unawaited(
      p
          .animateTo(
            p.minScrollExtent,
            duration: HermesMotion.page,
            curve: Curves.easeOutCubic,
          )
          .then((_) {
            if (mounted) _unfreeze();
          }),
    );
  }

  List<String> _lastItemKeys = const [];

  HostedGroupMember? _memberForTask(String taskId) {
    for (final e in _events.reversed) {
      if (e.activity.taskId == taskId) {
        return roomMemberById(e.activity.memberId, _room.members);
      }
    }
    return null;
  }

  Widget _entry(RoomTranscriptEntry entry, Strings s, List<String> handles) {
    return switch (entry) {
      RoomDaySeparator(:final day) => RoomSeparator(
        key: ValueKey('room-day-${entry.key}'),
        label: roomDayLabel(s, day, _now),
      ),
      RoomNewSinceDivider() => RoomSeparator(
        key: const ValueKey('room-new-since'),
        label: s.roomNewSinceYouLeft,
        highlight: true,
      ),
      RoomRoundDivider(:final round) => RoomSeparator(
        key: ValueKey('room-round-divider-${entry.key}'),
        label: s.roomRoundLabel(round),
      ),
      RoomPassesEntry() => RoomPassesLine(
        entry: entry,
        members: _room.members,
        profileFor: widget.profileFor,
        onOpenActivity: () => unawaited(_openActivity()),
      ),
      RoomMessageEntry() => RoomMessageTile(
        key: ValueKey(entry.key),
        entry: entry,
        profile: entry.member == null ? null : widget.profileFor(entry.member!),
        avatarCache: widget.avatarCache,
        mentionHandles: handles,
        attachmentActions: widget.attachmentActions,
        onReplyInThread:
            widget.capabilities.canSend && entry.event.threadId != null
            ? () => _replyInThread(entry)
            : null,
        onOpenThread: entry.thread == null
            ? null
            : () => unawaited(_openThread(entry.thread!.threadId)),
        onMention: _openMention,
        onOpenQuote: entry.quote == null
            ? null
            : () => unawaited(_openQuote(entry.quote!.eventId)),
        highlighted: entry.event.eventId == _highlightedEventId,
      ),
    };
  }

  /// Handles whose mention opens something: members with a local profile
  /// when the host can open them (same rule as the members sheet). Peers,
  /// `@all` and `@everyone` stay plain text rather than dead links.
  /// The room's mention chips, kept while the members, what can be opened
  /// and the faces stay the same: a new message must not re-parse the
  /// messages already on screen.
  RoomMentionChips _mentionChips(List<String> openable) {
    final inputs = [
      _room.members,
      openable.join('\u0000'),
      widget.profileFor,
      widget.avatarCache,
    ];
    final cached = _chips;
    if (cached != null && _sameInputs(_chipsInputs, inputs)) return cached;
    _chipsInputs = inputs;
    return _chips = RoomMentionChips(
      members: _room.members,
      profileFor: widget.profileFor,
      avatarCache: widget.avatarCache,
      openable: openable,
      onOpen: _openMention,
    );
  }

  List<Object?>? _chipsInputs;
  RoomMentionChips? _chips;

  List<String> _openableHandles() => [
    if (widget.onOpenMember != null)
      for (final m in _room.members)
        if (widget.profileFor(m) != null) m.handle,
  ];

  void _openMention(String handle) {
    final member = _room.members
        .where((m) => m.handle.toLowerCase() == handle.toLowerCase())
        .firstOrNull;
    if (member != null) widget.onOpenMember?.call(member);
  }

  /// Inputs the transcript depends on. Typing, focus, dictation and working
  /// timers change none of them, so the transcript subtree is reused as is
  /// (identical widget = no rebuild of any message).
  List<Object?> _transcriptInputs(Locale locale) => [
    _log,
    _driver,
    _room,
    _reading,
    _arrivedThroughSeq,
    _landPending,
    _dismissedTasks,
    _lastSeenSeq,
    _lastSeenLoaded,
    _localLoaded,
    _threadId == null,
    _retrying.join(','),
    _answering.join(','),
    _prompts,
    _promptBusy.join(','),
    _stall,
    _resuming,
    _outboxVersion,
    _highlightedEventId ?? '',
    locale,
    widget,
    DateUtils.dateOnly(_now),
  ];

  List<Object?>? _viewInputs;
  ({Widget widget, int unread, bool repliesToYou})? _view;
  List<Object?>? _roundInputs;
  RoomRoundModel? _round;

  static bool _sameInputs(List<Object?>? a, List<Object?> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] is String ||
          a[i] is bool ||
          a[i] is int ||
          a[i] is DateTime ||
          a[i] is Locale) {
        if (a[i] != b[i]) return false;
      } else if (!identical(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }

  RoomRoundModel? _roundView() {
    final now = _now;
    final inputs = [
      _log,
      _driver,
      _room,
      _dismissedTasks,
      _prompts,
      _live,
      // Without driver status an open turn expires with time.
      if (_driver == null) now.millisecondsSinceEpoch ~/ 10000,
    ];
    if (_sameInputs(_roundInputs, inputs)) return _round;
    _roundInputs = inputs;
    return _round = _visibleRound(
      deriveRoomRound(
        events: _events,
        members: _room.members,
        driverStatus: _driver,
        now: now,
        memberPrompts: _prompts,
        live: _live,
      ),
    );
  }

  /// Starts fetching the newest images of the room log as soon as the log
  /// changes, before their rows are built (lazy list), so a row scrolled
  /// into view paints from the private cache. Bounded per pass; the
  /// prefetcher dedupes, caps concurrency and waits while App Lock is on.
  void _prefetchRoomMedia(List<RoomTranscriptEntry> transcript) {
    final actions = widget.attachmentActions;
    if (actions == null || actions is! RoomAttachmentCache) return;
    final cache = actions as RoomAttachmentCache;
    var queued = 0;
    for (var i = transcript.length - 1; i >= 0 && queued < 12; i--) {
      final entry = transcript[i];
      if (entry is! RoomMessageEntry) continue;
      for (final ref in entry.body.attachments) {
        if (!ref.isImage || !actions.canFetch(ref)) continue;
        cache.prefetch(ref);
        queued++;
      }
    }
  }

  ({Widget widget, int unread, bool repliesToYou}) _transcriptView(
    Strings s,
    HermesThemeColors colors,
  ) {
    final inputs = _transcriptInputs(Localizations.localeOf(context));
    final cached = _view;
    if (cached != null && _sameInputs(_viewInputs, inputs)) return cached;
    _viewInputs = inputs;
    final transcript = buildRoomTranscript(
      events: _events,
      members: _room.members,
      lastSeenSeq: _lastSeenLoaded ? _lastSeenSeq : null,
      arrivedThroughSeq: _arrivedThroughSeq,
    );
    _prefetchRoomMedia(transcript);
    final handles = _openableHandles();
    // Chronological items (oldest first), each with a stable identity.
    final items = <_RoomItem>[
      for (final entry in transcript)
        (
          key: entry.key,
          kind: entry is RoomMessageEntry
              ? roomEventUnreadKind(entry.event)
              : UnreadRowKind.quiet,
          seq: entry is RoomMessageEntry ? entry.event.sequence : 0,
          build: () => _entry(entry, s, handles),
        ),
      for (final message in _visibleOutbox())
        (
          key: 'room-pending-${message.attempt.clientEventId}',
          kind: UnreadRowKind.own,
          seq: 0,
          build: () => RoomPendingMessageTile(
            key: ValueKey('room-pending-${message.attempt.clientEventId}'),
            id: message.attempt.clientEventId,
            text: message.text,
            attachments: message.attachments,
            failed: message.failed,
            onRetry: () => _retrySend(message),
            onEdit: () => _takeBackSend(message),
          ),
        ),
      for (final card in _inlineCards())
        (
          key: (card.key! as ValueKey<String>).value,
          kind: UnreadRowKind.quiet,
          seq: 0,
          build: () => card,
        ),
      // Whoever is replying right now, where the answer will appear.
      for (final row in _roundView()?.rows ?? const <RoomRoundRow>[])
        if (row.state == RoomTurnState.working)
          (
            key: 'room-typing-${row.member.memberId}',
            kind: UnreadRowKind.quiet,
            seq: 0,
            build: () => RoomTypingRow(
              key: ValueKey('room-typing-${row.member.memberId}'),
              member: row.member,
              name: roomSpeakerName(
                row.member,
                null,
                widget.profileFor(row.member),
              ),
              profile: widget.profileFor(row.member),
              avatarCache: widget.avatarCache,
            ),
          ),
    ];
    _lastItemKeys = [for (final i in items) i.key];
    _lastHistoryKey = transcript.isEmpty ? null : transcript.last.key;
    _builtThroughSeq = _log?.latestSeq ?? 0;
    if (_landPending && _lastSeenLoaded && _log != null) {
      // Entry (or return after leaving) with news from while away: open
      // with the divider at the top, the history above it in the center.
      // Decided only once the log is here: consumed on an empty transcript
      // (read marker loaded before the first read) the room opened at the
      // bottom with the divider out of sight.
      _landPending = false;
      final at = transcript.indexWhere((e) => e is RoomNewSinceDivider);
      if (at > 0 && _reading == null) {
        _reading = (
          boundary: transcript[at - 1].key,
          ceiling: _arrivedThroughSeq ?? _log?.latestSeq ?? 0,
        );
        _transcriptScroll.requestLanding(
          context: _landingContext + _headerInset,
        );
      }
    }
    var reading = _reading;
    var boundary = transcript.length - 1;
    if (reading != null) {
      boundary = items.indexWhere((i) => i.key == reading!.boundary);
      if (boundary < 0) {
        // The boundary row is gone (log reset): follow again.
        reading = _reading = null;
        _transcriptScroll.releaseLanding();
        boundary = transcript.length - 1;
      }
    }
    final anchored = items.sublist(0, boundary + 1);
    final newer = items.sublist(boundary + 1);
    final unread = reading == null
        ? 0
        : unreadNewsAfter<_RoomItem>(
            newer,
            baseline: reading.ceiling,
            positionOf: (i) => i.seq,
            kindOf: (i) => i.kind,
          );
    // The pill says "New replies to your message" when what arrived below
    // answers the owner's newest message (the one just sent or replied).
    final answering = reading == null || unread == 0
        ? const <String>{}
        : _answersToNewestOwnMessage(transcript);
    final ceiling = reading?.ceiling ?? 0;
    final repliesToYou =
        answering.isNotEmpty &&
        newer.any((i) => i.seq > ceiling && answering.contains(i.key));
    _viewInputs = _transcriptInputs(Localizations.localeOf(context));
    final Widget view = items.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              // No log yet (no view read this room in this session): its
              // conversation is unknown until the first read, not empty.
              child: _log == null
                  ? Text(
                      s.commonLoading,
                      key: const ValueKey('room-loading'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.textSecondary),
                    )
                  : Text(
                      s.roomEmpty,
                      key: const ValueKey('room-empty'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.textSecondary),
                    ),
            ),
          )
        : NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: KeyedSubtree(
              key: _transcriptKey,
              child: MentionChipScope(
                resolver: _mentionChips(handles),
                child: ValueListenableBuilder<double>(
                  valueListenable: _composerExtent,
                  builder: (context, composerExtent, _) {
                    // The last message rests above the notch tab, which sits
                    // on the composer's top edge.
                    final bottomInset = composerExtent + kChatNotchHeight;
                    _transcriptScroll.centerReserve = newer.isEmpty
                        ? bottomInset
                        : 0;
                    return CustomScrollView(
                      key: const ValueKey('room-transcript'),
                      controller: _transcriptScroll,
                      reverse: true,
                      center: _centerKey,
                      slivers: [
                        // Under the floating composer: the newest row rests
                        // above it and scrolls under it, never behind a band.
                        // The reserve is the bottom-most thing in the list:
                        // below the newer rows when there are any, else the
                        // leading edge of the center sliver (so a short room
                        // has no slack to drag its last message under the
                        // composer).
                        if (newer.isNotEmpty)
                          SliverToBoxAdapter(
                            key: const ValueKey('room-bottom-inset'),
                            child: SizedBox(height: bottomInset),
                          ),
                        // Newer than what the user is
                        // reading: grows below it.
                        SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) => newer[index].build(),
                            childCount: newer.length,
                          ),
                        ),
                        SliverPadding(
                          key: _centerKey,
                          // Reverse list: `bottom` is the leading (lowest)
                          // edge.
                          padding: EdgeInsets.only(
                            top: 8,
                            bottom: newer.isEmpty ? bottomInset : 0,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) =>
                                  anchored[anchored.length - 1 - index].build(),
                              childCount: anchored.length,
                            ),
                          ),
                        ),
                        // Under the floating header: the oldest row is never
                        // hidden behind it.
                        SliverToBoxAdapter(
                          key: const ValueKey('room-top-inset'),
                          child: SizedBox(height: _headerInset),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
    return _view = (widget: view, unread: unread, repliesToYou: repliesToYou);
  }

  /// Keys of member messages answering the owner's newest message.
  Set<String> _answersToNewestOwnMessage(List<RoomTranscriptEntry> entries) {
    String? newest;
    for (final e in entries.reversed) {
      if (e is RoomMessageEntry && e.isUser) {
        newest = e.event.eventId;
        break;
      }
    }
    if (newest == null) return const {};
    return {
      for (final e in entries)
        if (e is RoomMessageEntry &&
            !e.isUser &&
            e.event.activity.discussionId == newest)
          e.key,
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final round = _roundView();
    _headerInset = FloatingChatHeader.insetFor(context);
    final view = _transcriptView(s, colors);
    if (!_openAnchored && _lastItemKeys.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _anchorOnOpen());
    }
    String nameOf(HostedGroupMember m) =>
        roomSpeakerName(m, null, widget.profileFor(m));
    final idleStatus = _statusLine(s, round);
    final summary = roomStripSummary(
      s,
      round: round,
      idleStatus: idleStatus,
      nameOf: nameOf,
      now: _now,
    );
    // The same line without its clock: what the island says, once. The
    // clock rides after the room's name while one member replies.
    final summaryLine = roomStripSummary(
      s,
      round: round,
      idleStatus: idleStatus,
      nameOf: nameOf,
    );
    final replying = [
      for (final r in round?.rows ?? const <RoomRoundRow>[])
        if (r.state == RoomTurnState.working) r,
    ];
    final replyingSince = replying.length == 1 ? replying.single.since : null;
    _armAgoTick();
    final detailOpen = _detailOpen && round != null;
    return Scaffold(
      key: const ValueKey('room-screen'),
      body: Stack(
        children: [
          _body(s, colors, round, view, detailOpen),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: RoomHeaderBar(
              title: widget.displayName ?? _room.name,
              status: summary,
              line: summaryLine,
              elapsed: replyingSince == null
                  ? null
                  : roomElapsed(_now.difference(replyingSince)),
              members: _room.members,
              states: {
                for (final r in round?.rows ?? const <RoomRoundRow>[])
                  r.member.memberId: r.state,
              },
              lineTone: _lineTone,
              showIdleStatus: _showsStopped,
              profileFor: widget.profileFor,
              avatarCache: widget.avatarCache,
              roomAvatar: widget.roomAvatar,
              onOpenDetail: () => _openHeaderDetail(round),
              onMore: () => unawaited(_openMenu()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(
    Strings s,
    HermesThemeColors colors,
    RoomRoundModel? round,
    ({Widget widget, int unread, bool repliesToYou}) view,
    bool detailOpen,
  ) {
    return SafeArea(
      top: false,
      // The real height left (after app bar, safe area and IME) bounds the
      // composer so it never overflows in landscape with the keyboard.
      child: LayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.maxHeight;
          // The transcript fills the whole body and scrolls under the
          // floating composer; nothing is painted above the composer
          // (pm1215), and behind it the foot's scrim dims what passes.
          return Stack(
            children: [
              Positioned.fill(
                child: FocusScope(node: _transcriptFocus, child: view.widget),
              ),
              if (unreadPillVisible(
                present: _presence.present,
                reading: _reading != null,
                count: view.unread,
              ))
                ValueListenableBuilder<double>(
                  valueListenable: _composerExtent,
                  builder: (context, extent, child) => Positioned(
                    // Above the notch tab.
                    bottom: extent + 8 + kChatNotchHeight,
                    left: 0,
                    right: 0,
                    child: child!,
                  ),
                  child: Center(
                    child: RoomNewPill(
                      count: view.unread,
                      repliesToYou: view.repliesToYou,
                      onTap: _toBottom,
                    ),
                  ),
                ),
              if (detailOpen) ...[
                Positioned.fill(
                  child: GestureDetector(
                    key: const ValueKey('room-round-sheet-barrier'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _setDetailOpen(false),
                    child: ColoredBox(
                      color: colors.background.withValues(alpha: 0.35),
                    ),
                  ),
                ),
                Positioned(
                  top: _headerInset + 4,
                  left: 8,
                  right: 8,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(120, available * 0.55),
                    ),
                    // Sin sombra de elevación (L3b): la línea del chrome
                    // recorta el detalle sobre la conversación.
                    child: Material(
                      color: colors.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(color: HermesChrome.of(colors).line),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SingleChildScrollView(
                        child: RoomRoundDetail(
                          round: round!,
                          now: _now,
                          profileFor: widget.profileFor,
                          avatarCache: widget.avatarCache,
                          onStopAll: widget.capabilities.canStop && !_stopping
                              ? () => unawaited(_stop())
                              : null,
                          onRetry: widget.capabilities.canRetry
                              ? (row) {
                                  final task = row.taskId;
                                  if (task != null) {
                                    unawaited(_retry(task));
                                  }
                                }
                              : null,
                          approvals: _sheetApprovals(),
                          onOpenReply: (eventId) {
                            _setDetailOpen(false);
                            unawaited(_openQuote(eventId));
                          },
                          onOpenMembers: () {
                            _setDetailOpen(false);
                            unawaited(_openMembers());
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              // The foot of the page (owner, QA 9529): behind the composer
              // a message that scrolls past dissolves into the page, so it
              // never reads through it or beside it. Behind the composer
              // only: the slot above it, where the notch rides, stays bare.
              ValueListenableBuilder<double>(
                valueListenable: _composerExtent,
                builder: (context, extent, child) => Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: math.max(0, extent - kComposerFadeHeight),
                  child: child!,
                ),
                child: const HermesBottomScrim(
                  key: ValueKey('room-foot-scrim'),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ExtentReporter(
                  onExtent: _setComposerExtent,
                  child: Column(
                    key: const ValueKey('room-bottom-stack'),
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // pm1215 (owner, QA 9494): an empty slot where the
                      // notch tab rides, painted with nothing, like under
                      // the floating header: the transcript stays visible
                      // under and around the composer. Only the composer
                      // pill and the notch have a surface.
                      const IgnorePointer(
                        child: SizedBox(
                          key: ValueKey('room-bottom-gap'),
                          height: kComposerFadeHeight,
                        ),
                      ),
                      if (_stale) _staleStatus(s, colors),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: math.max(
                            0,
                            math.min(available * 0.6, available - 48),
                          ),
                        ),
                        child: SingleChildScrollView(
                          reverse: true,
                          child: ListenableBuilder(
                            listenable: Listenable.merge([
                              _composer,
                              _focus,
                              widget.dictation,
                            ]),
                            builder: (context, _) => _composerArea(s),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // QA 9494: the chat's notch, attached to the composer's top
              // edge (just below the empty slot); it opens the room menu (members,
              // threads, files, activity, notifications, settings). Painted
              // after the bottom stack.
              ValueListenableBuilder<double>(
                valueListenable: _composerExtent,
                builder: (context, extent, child) => Positioned(
                  left: 0,
                  right: 0,
                  bottom: math.max(0, extent - kComposerFadeHeight),
                  height: kChatNotchSlotHeight,
                  child: child!,
                ),
                child: Center(
                  child: RepaintBoundary(
                    child: ChatNotch(
                      key: const ValueKey('room-notch'),
                      open: _menuOpen,
                      semanticLabel: s.roomNotchLabel,
                      onOpen: () => unawaited(_openMenu()),
                      horizontalSwipeEnabled: false,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Thread sheet page: the thread's messages with the same group layout.
class _RoomThreadPage extends StatefulWidget {
  final List<HostedGroupEvent> messages;
  final List<HostedGroupMember> members;
  final RoomProfileResolver profileFor;
  final MissionProfileAvatarCache? avatarCache;
  final RoomAttachmentActions? attachmentActions;
  final bool canReply;
  final List<String> mentionHandles;
  final ValueChanged<String> onMention;
  final VoidCallback onReply;

  /// «N respuestas» under the title (ccode `ThreadBar`); null: unknown.
  final int? replies;

  const _RoomThreadPage({
    required this.messages,
    this.replies,
    required this.members,
    required this.profileFor,
    required this.avatarCache,
    required this.attachmentActions,
    required this.canReply,
    required this.mentionHandles,
    required this.onMention,
    required this.onReply,
  });

  @override
  State<_RoomThreadPage> createState() => _RoomThreadPageState();
}

class _RoomThreadPageState extends State<_RoomThreadPage> {
  /// Kept while the members, what can be opened and the faces stay the
  /// same: the keyboard or a turn of the phone rebuilds the page and must
  /// not re-parse every message of the thread (REVIEW-R5-B #17).
  RoomMentionChips? _chips;
  List<Object?>? _chipsInputs;

  RoomMentionChips get _mentionChips {
    final inputs = [
      widget.members,
      widget.mentionHandles.join('\u0000'),
      widget.profileFor,
      widget.avatarCache,
    ];
    final cached = _chips;
    if (cached != null && _sameChipInputs(_chipsInputs, inputs)) return cached;
    _chipsInputs = inputs;
    return _chips = RoomMentionChips(
      members: widget.members,
      profileFor: widget.profileFor,
      avatarCache: widget.avatarCache,
      openable: widget.mentionHandles,
      // The newest callback, without a new resolver for a new closure.
      onOpen: (handle) => widget.onMention(handle),
    );
  }

  static bool _sameChipInputs(List<Object?>? a, List<Object?> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final same = a[i] is String ? a[i] == b[i] : identical(a[i], b[i]);
      if (!same) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final messages = widget.messages;
    final members = widget.members;
    final profileFor = widget.profileFor;
    final avatarCache = widget.avatarCache;
    final attachmentActions = widget.attachmentActions;
    final canReply = widget.canReply;
    final mentionHandles = widget.mentionHandles;
    final onMention = widget.onMention;
    final onReply = widget.onReply;
    final entries = buildRoomTranscript(
      events: messages,
      members: members,
    ).whereType<RoomMessageEntry>().toList();
    return Scaffold(
      key: const ValueKey('room-thread-page'),
      appBar: HermesAppBar(
        // «Volver a la sala» (ccode `ThreadBar`): the back arrow says where
        // it goes.
        leading: IconButton(
          key: const ValueKey('room-thread-back'),
          tooltip: s.roomThreadBack,
          icon: const Icon(HIcons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(s.roomThreadTitle),
        titleBadge: widget.replies == null
            ? null
            : Text(
                s.roomThreadReplies(widget.replies!),
                key: const ValueKey('room-thread-replies'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: HermesType.sectionSize,
                  color: Theme.of(context).hermes.textSecondary,
                ),
              ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: MentionChipScope(
                resolver: _mentionChips,
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 12),
                  itemCount: entries.length,
                  itemBuilder: (_, index) => RoomMessageTile(
                    entry: RoomMessageEntry(
                      event: entries[index].event,
                      body: entries[index].body,
                      member: entries[index].member,
                      firstOfRun: entries[index].firstOfRun,
                    ),
                    profile: entries[index].member == null
                        ? null
                        : profileFor(entries[index].member!),
                    avatarCache: avatarCache,
                    mentionHandles: mentionHandles,
                    attachmentActions: attachmentActions,
                    onMention: onMention,
                  ),
                ),
              ),
            ),
            if (canReply)
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  key: const ValueKey('room-thread-reply'),
                  onPressed: onReply,
                  icon: const Icon(HIcons.reply_rounded),
                  label: Text(s.roomReplyInThread),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One message sent from this screen and not yet acknowledged.
final class _OutgoingMessage {
  /// Reused on retry, so the server keeps the send idempotent.
  final HostedGroupSendAttempt attempt;
  final String text;
  final List<AttachmentDraft> attachments;
  bool failed = false;

  /// Receipts of the files already kept in the room's store, by draft id:
  /// a retry never uploads them again.
  final Map<String, HostedGroupAttachment> uploaded = {};

  /// Retention of [attachments]' private copies while the message is in
  /// the outbox (`AttachmentOwnershipCoordinator.retainProducer`).
  int? owner;

  /// Settles once the message is in the room's durable outbox (or that
  /// write failed); never throws.
  Future<void>? persisted;

  /// Managed paths of the files already uploaded through the Dashboard, by
  /// draft id: a retry never uploads them again under a new name.
  final Map<String, String> dashboardPaths = {};

  _OutgoingMessage({
    required this.attempt,
    required this.text,
    required this.attachments,
    this.owner,
  });
}
