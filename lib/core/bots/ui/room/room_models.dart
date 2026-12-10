/// Pure presentation models for the hosted Room screen (spec 070 S3).
///
/// Everything here is derived from server evidence only: the `groups.log`
/// events, the room members and `groups.state.driver_status`. No timers, no
/// Console-only state (except the local "last seen" sequence for the
/// "new since you left" divider, which is per-device UI state).
library;

import 'package:flutter/painting.dart' show Color, HSLColor;

import '../../../models/agent_profile.dart';
import '../../../models/hosted_groups.dart';
import '../../../utils/plain_preview.dart';
import '../../../utils/unread_rules.dart';
import '../../../models/room_member_status.dart' show resolveRoomRecipients;
import '../../../widgets/mission_profile_avatar.dart'
    show MissionProfileAvatarCache;
import '../../data/room_member_live.dart';
import '../../data/room_member_prompts.dart';
import '../../state/bot_presence.dart';
import '../bot_identity.dart';

export '../../data/room_member_prompts.dart';
export '../../data/room_member_live.dart';
export '../bot_identity.dart' show botIdentityColor;

// ─── Attachments (gap G1 interim) ───────────────────────────────────────────

/// Header Desktop appends to a member turn when it staged files
/// (`apps/desktop/.../hermes-bots/group-turns.ts::groupTurnAttachmentSuffix`).
const String roomAttachmentHeader =
    'Attached files staged in your session workspace:';

const Set<String> _imageExtensions = {
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.heic',
  '.bmp',
};

/// One file of the room's own attachment store: the durable id of the
/// message whose `attachments` manifest lists it, and that manifest entry.
final class RoomStoredFile {
  final String eventId;
  final HostedGroupAttachment attachment;

  const RoomStoredFile({required this.eventId, required this.attachment});
}

/// One staged file referenced from a room message: `name → @file:/abs/path`,
/// or ([stored]) a file of the room's own attachment store.
final class RoomAttachmentRef {
  final String name;

  /// Absolute path on the room's gateway host (Dashboard managed fs). For a
  /// [stored] file only its identity on screen (`room-store:<event>/<id>`),
  /// never a path.
  final String path;

  /// Set for a file of the room's own store, read by its ids
  /// (`groups.attachment.download`), never by [path].
  final RoomStoredFile? stored;

  const RoomAttachmentRef({
    required this.name,
    required this.path,
    this.stored,
  });

  /// [file] of the stored message [eventId] (its durable id).
  factory RoomAttachmentRef.stored(
    String eventId,
    HostedGroupAttachment file,
  ) => RoomAttachmentRef(
    name: file.displayName,
    path: 'room-store:$eventId/${file.attachmentId}',
    stored: RoomStoredFile(eventId: eventId, attachment: file),
  );

  bool get isImage {
    // A stored file is what its manifest kind says, whatever its name.
    final file = stored;
    if (file != null) return file.attachment.kind == 'image';
    final lower = name.toLowerCase();
    return _imageExtensions.any(lower.endsWith);
  }

  @override
  bool operator ==(Object other) =>
      other is RoomAttachmentRef &&
      other.name == name &&
      other.path == path &&
      other.stored?.eventId == stored?.eventId &&
      other.stored?.attachment.attachmentId == stored?.attachment.attachmentId;

  @override
  int get hashCode => Object.hash(
    name,
    path,
    stored?.eventId,
    stored?.attachment.attachmentId,
  );
}

/// A room message split into its Markdown body and trailing attachments.
final class RoomMessageBody {
  final String text;
  final List<RoomAttachmentRef> attachments;

  const RoomMessageBody(this.text, this.attachments);
}

final RegExp _needsQuoting = RegExp(r'''[\s()\[\]{}<>"'`]''');

String _formatRefValue(String value) {
  if (!_needsQuoting.hasMatch(value)) return value;
  for (final quote in const ['`', '"', "'"]) {
    if (!value.contains(quote)) return '$quote$value$quote';
  }
  return value;
}

String _unquote(String value) {
  final v = value.trim();
  if (v.length >= 2) {
    for (final quote in const ['`', '"', "'"]) {
      if (v.startsWith(quote) && v.endsWith(quote)) {
        return v.substring(1, v.length - 1);
      }
    }
  }
  return v;
}

bool _safeAbsolutePath(String path) =>
    path.startsWith('/') &&
    !path.startsWith('//') &&
    path.length <= 2048 &&
    !path.split('/').any((segment) => segment == '..' || segment == '.') &&
    !path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);

/// Appends Desktop's reference suffix to [text] (same wording and
/// `name → @file:<path>` lines), so members and Desktop read the same thing.
String appendRoomAttachmentSuffix(String text, List<RoomAttachmentRef> refs) {
  if (refs.isEmpty) return text;
  final lines = [
    for (final ref in refs) '${ref.name} → @file:${_formatRefValue(ref.path)}',
  ];
  final body = text.trimRight();
  final suffix = '$roomAttachmentHeader\n${lines.join('\n')}';
  return body.isEmpty ? suffix : '$body\n\n$suffix';
}

/// A whole line holding exactly `MEDIA:<absolute path>` (Hermes' native
/// media convention, passed through as text by the bot room adapter).
/// Inline mentions inside prose never match.
final RegExp _mediaLineRe = RegExp(r'^\s*MEDIA:\s*(\S(?:.*\S)?)\s*$');

/// Lifts `MEDIA:<path>` lines out of [body] (outside code fences) into
/// attachment refs, so bot members' images render as previews instead of
/// raw paths. Lines whose path is not a safe absolute path stay text.
RoomMessageBody _liftMediaLines(RoomMessageBody body) {
  if (!body.text.contains('MEDIA:')) return body;
  final kept = <String>[];
  final refs = <RoomAttachmentRef>[];
  var inFence = false;
  for (final line in body.text.split('\n')) {
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      kept.add(line);
      continue;
    }
    final match = inFence ? null : _mediaLineRe.firstMatch(line);
    final path = match == null ? null : _unquote(match.group(1)!);
    if (path == null || !_safeAbsolutePath(path)) {
      kept.add(line);
      continue;
    }
    final leaf = path.split('/').where((part) => part.isNotEmpty).lastOrNull;
    if (leaf == null || leaf.length > 255) {
      kept.add(line);
      continue;
    }
    refs.add(RoomAttachmentRef(name: leaf, path: path));
  }
  if (refs.isEmpty) return body;
  return RoomMessageBody(
    kept.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim(),
    List.unmodifiable([...refs, ...body.attachments]),
  );
}

/// Splits a trailing attachment suffix off [text], and lifts whole-line
/// `MEDIA:<path>` directives into attachments. Anything malformed stays
/// part of the Markdown body (never silently dropped).
RoomMessageBody parseRoomMessageText(String text) =>
    _liftMediaLines(_parseAttachmentSuffix(text));

RoomMessageBody _parseAttachmentSuffix(String text) {
  final index = text.lastIndexOf(roomAttachmentHeader);
  if (index < 0) return RoomMessageBody(text, const []);
  if (index > 0 && text[index - 1] != '\n') {
    return RoomMessageBody(text, const []);
  }
  final tail = text
      .substring(index + roomAttachmentHeader.length)
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  if (tail.isEmpty) return RoomMessageBody(text, const []);
  final refs = <RoomAttachmentRef>[];
  for (final line in tail) {
    final arrow = line.indexOf(' → ');
    if (arrow <= 0) return RoomMessageBody(text, const []);
    final name = line.substring(0, arrow).trim();
    var ref = line.substring(arrow + 3).trim();
    if (ref.startsWith('@file:')) ref = ref.substring(6);
    final path = _unquote(ref);
    if (name.isEmpty || name.length > 255 || !_safeAbsolutePath(path)) {
      return RoomMessageBody(text, const []);
    }
    refs.add(RoomAttachmentRef(name: name, path: path));
  }
  return RoomMessageBody(
    text.substring(0, index).trimRight(),
    List.unmodifiable(refs),
  );
}

// ─── Mentions ────────────────────────────────────────────────────────────────

/// Link scheme used to render `@handle` mentions as accent links.
const String roomMentionScheme = 'hermes-mention';

final RegExp _mentionToken = RegExp(
  r'(^|[^\w/\[@])@([A-Za-z0-9][A-Za-z0-9._:-]*)',
);

String _linkifyPlain(String text, Set<String> handles) =>
    text.replaceAllMapped(_mentionToken, (match) {
      var handle = match[2]!;
      var trailing = '';
      while (handle.isNotEmpty && '.:-'.contains(handle[handle.length - 1])) {
        trailing = handle[handle.length - 1] + trailing;
        handle = handle.substring(0, handle.length - 1);
      }
      if (!handles.contains(handle.toLowerCase())) return match[0]!;
      return '${match[1]}[@$handle]($roomMentionScheme:$handle)$trailing';
    });

/// Turns known `@handle` mentions into accent links, never inside fenced or
/// inline code.
String linkifyRoomMentions(String markdown, Iterable<String> knownHandles) {
  final handles = {for (final h in knownHandles) h.toLowerCase()};
  if (handles.isEmpty || !markdown.contains('@')) return markdown;
  final out = StringBuffer();
  var fenced = false;
  final lines = markdown.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trimLeft().startsWith('```') ||
        line.trimLeft().startsWith('~~~')) {
      fenced = !fenced;
      out.write(line);
    } else if (fenced || line.startsWith('    ')) {
      out.write(line);
    } else {
      final parts = line.split('`');
      for (var p = 0; p < parts.length; p++) {
        if (p > 0) out.write('`');
        out.write(p.isEven ? _linkifyPlain(parts[p], handles) : parts[p]);
      }
    }
    if (i < lines.length - 1) out.write('\n');
  }
  return out.toString();
}

// ─── Identity ───────────────────────────────────────────────────────────────

/// Stable identity colour of a member: the colour of the face the user
/// sees for it (the Blobatar head for procedural faces; the Bot's own
/// `ui_meta` colour for raster avatars), or a hue hashed from its handle
/// when the member has no local profile. Names, mentions and accents use it
/// so a bot looks the same in the roster, the room and its Bot Chat.
Color roomMemberColor(
  String handle, {
  AgentProfile? profile,
  MissionProfileAvatarCache? avatarCache,
}) {
  if (profile != null) {
    return botIdentityColor(profile, avatarCache: avatarCache);
  }
  var hash = 0x811c9dc5;
  for (final unit in handle.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  final hue = (hash & 0x7fffffff) % 360;
  return HSLColor.fromAHSL(1, hue.toDouble(), 0.55, 0.64).toColor();
}

HostedGroupMember? roomMemberForActor(
  HostedGroupActor actor,
  List<HostedGroupMember> members,
) {
  for (final member in members) {
    if (member.memberId == actor.id) return member;
  }
  for (final member in members) {
    if (member.owner.connectionId == actor.connectionId &&
        member.owner.profile == actor.profile) {
      return member;
    }
  }
  return null;
}

HostedGroupMember? roomMemberById(
  String? memberId,
  List<HostedGroupMember> members,
) {
  if (memberId == null) return null;
  for (final member in members) {
    if (member.memberId == memberId) return member;
  }
  return null;
}

DateTime roomEventTime(HostedGroupEvent event) {
  final value = event.createdAt.toDouble();
  final ms = value < 1e12 ? (value * 1000).round() : value.round();
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

// ─── Transcript ──────────────────────────────────────────────────────────────

sealed class RoomTranscriptEntry {
  const RoomTranscriptEntry();
  String get key;
}

final class RoomDaySeparator extends RoomTranscriptEntry {
  final DateTime day;
  const RoomDaySeparator(this.day);
  @override
  String get key => 'day-${day.year}-${day.month}-${day.day}';
}

final class RoomNewSinceDivider extends RoomTranscriptEntry {
  const RoomNewSinceDivider();
  @override
  String get key => 'new-since';
}

final class RoomRoundDivider extends RoomTranscriptEntry {
  /// 1-based round number as shown to the user.
  final int round;
  final String discussionId;
  const RoomRoundDivider(this.round, this.discussionId);
  @override
  String get key => 'round-$discussionId-$round';
}

final class RoomThreadSummary {
  final String threadId;
  final int replies;
  final HostedGroupActor? lastActor;
  const RoomThreadSummary({
    required this.threadId,
    required this.replies,
    required this.lastActor,
  });
}

/// rp1215: the owner's message a member reply answers, from the server's
/// own coordinate: every `message.member` carries `discussion_event_id`, the
/// event id of the `message.user` that opened its discussion (the round
/// trigger, `gateway/hosted_room_discussion.py::_turn_coordinates`). Hermes
/// publishes no finer `reply_to`, so all replies of a round quote the same
/// message. Never guessed: no quote when that message is not in the log.
final class RoomReplyQuote {
  /// Event id of the quoted message.
  final String eventId;

  /// One-line plain preview of its text (or its attachment names).
  final String preview;

  /// Who wrote the quoted message; null when it is the owner's ("You").
  final String? speaker;

  const RoomReplyQuote({
    required this.eventId,
    required this.preview,
    this.speaker,
  });
}


final class RoomMessageEntry extends RoomTranscriptEntry {
  final HostedGroupEvent event;
  final RoomMessageBody body;
  final HostedGroupMember? member;
  final bool firstOfRun;
  final RoomThreadSummary? thread;

  /// Owner message this member reply answers (first reply of a run only):
  /// the message that opened the discussion. Console-only, never guessed.
  final RoomReplyQuote? quote;

  const RoomMessageEntry({
    required this.event,
    required this.body,
    required this.member,
    required this.firstOfRun,
    this.thread,
    this.quote,
  });

  /// The owner's own message (any device). A scheduled post (issue #238)
  /// is a `user` actor too but is not the owner's: see [isScheduled].
  bool get isUser => event.actor.isOwner;

  /// A post a cron job delivered to the room: a sender of its own, on the
  /// left, named after the job.
  bool get isScheduled => event.actor.isScheduled;

  /// A cron job's notice (`cron-notice:`), styled as a room notice.
  bool get isScheduledNotice => event.actor.isScheduledNotice;

  @override
  String get key => 'msg-${event.eventId}';
}

/// The single quiet "N passed · Activity ›" line after a discussion.
final class RoomPassesEntry extends RoomTranscriptEntry {
  final String discussionId;
  final List<String> memberIds;
  const RoomPassesEntry(this.discussionId, this.memberIds);
  @override
  String get key => 'passes-$discussionId';
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _speaker(HostedGroupEvent e) => '${e.actor.kind}:${e.actor.id}';

String? _memberLabel(HostedGroupMember? member) =>
    member?.displayName ?? member?.handle;

String? _discussionOf(HostedGroupEvent e) =>
    e.kind == 'message.user' ? e.eventId : e.activity.discussionId;

/// Messages of one thread (for the thread sheet), in order.
List<HostedGroupEvent> roomThreadMessages(
  List<HostedGroupEvent> events,
  String threadId,
) => [
  for (final e in events)
    if (e.publicText != null && e.threadId == threadId) e,
];

/// What a room log event is for the unread rules: the owner's messages
/// (from any device) are their own, members' messages and scheduled posts
/// (issue #238) are news, the rest (turn lifecycle, activity) is quiet.
UnreadRowKind roomEventUnreadKind(HostedGroupEvent e) {
  if (e.publicText == null) return UnreadRowKind.quiet;
  return switch (e.kind) {
    'message.user' when e.actor.isScheduled => UnreadRowKind.news,
    'message.user' => UnreadRowKind.own,
    'message.member' => UnreadRowKind.news,
    _ => UnreadRowKind.quiet,
  };
}

/// Builds the grouped group-chat transcript (oldest first).
List<RoomTranscriptEntry> buildRoomTranscript({
  required List<HostedGroupEvent> events,
  required List<HostedGroupMember> members,
  int? lastSeenSeq,
  int? arrivedThroughSeq,
  Duration runGap = const Duration(minutes: 5),
}) {
  final messages = [
    for (final e in events)
      if (e.publicText != null &&
          (e.kind == 'message.user' || e.kind == 'message.member'))
        e,
  ];
  // Every message stays in the timeline in log order, like Desktop rooms:
  // a reply in an existing thread and the answers it triggers land at the
  // bottom, where the owner is, never folded into a summary far above.
  final main = messages;
  // Where each passes line hangs: last message of the discussion.
  final lastMainOfDiscussion = <String, String>{};
  for (final e in main) {
    final discussion = _discussionOf(e);
    if (discussion != null) lastMainOfDiscussion[discussion] = e.eventId;
  }
  final passes = <String, List<String>>{};
  for (final e in events) {
    if (e.kind == 'turn.settled' &&
        e.activity.passed &&
        e.activity.discussionId != null &&
        e.activity.memberId != null) {
      final list = passes.putIfAbsent(e.activity.discussionId!, () => []);
      if (!list.contains(e.activity.memberId)) list.add(e.activity.memberId!);
    }
  }

  final byId = <String, HostedGroupEvent>{
    for (final e in messages) e.eventId: e,
  };
  // One preview per quoted message, however many replies quote it.
  final quotes = <String, RoomReplyQuote?>{};
  RoomReplyQuote? quoteOf(HostedGroupEvent target) =>
      quotes.putIfAbsent(target.eventId, () {
        final body = parseRoomMessageText(target.publicText!);
        // Bounded: a pasted page must not cost a full Markdown pass.
        final head = body.text.length > 600
            ? String.fromCharCodes(body.text.runes.take(600))
            : body.text;
        var preview = plainPreview(head, maxChars: 120);
        if (preview.isEmpty) {
          preview = [
            for (final a in body.attachments) withoutBidiControls(a.name),
            for (final a in target.attachments) a.displayName,
          ].join(', ');
        }
        if (preview.isEmpty) return null;
        return RoomReplyQuote(
          eventId: target.eventId,
          preview: preview,
          speaker: target.actor.isScheduled
              ? target.actor.publicLabel
              : target.kind == 'message.user'
              ? null
              : _memberLabel(roomMemberForActor(target.actor, members)) ??
                    target.actor.publicLabel,
        );
      });
  // The message a member reply answers: the owner message that opened its
  // discussion (the round's trigger).
  HostedGroupEvent? targetOf(HostedGroupEvent e) {
    if (e.kind != 'message.member') return null;
    final trigger = byId[e.activity.discussionId];
    return trigger?.kind == 'message.user' ? trigger : null;
  }

  final out = <RoomTranscriptEntry>[];
  HostedGroupEvent? previous;
  var breakRun = true;
  var newSinceShown = false;
  final seen = lastSeenSeq ?? 0;
  // One unread rule for every chat (unread_rules.dart): the divider marks
  // the first reply from someone else that arrived while the reader was
  // away (after the marker, up to what was there when they came back);
  // never the owner's own messages, never what arrives while reading.
  final firstNewIndex = seen <= 0
      ? null
      : unreadFirstAwayIndex<HostedGroupEvent>(
          main,
          seenThrough: seen,
          arrivedThrough: arrivedThroughSeq ?? (1 << 62),
          positionOf: (e) => e.sequence,
          kindOf: roomEventUnreadKind,
        );
  final firstNewSeq = firstNewIndex == null
      ? null
      : main[firstNewIndex].sequence;
  final roundOf = <String, int>{};
  for (final e in main) {
    final at = roomEventTime(e);
    if (previous == null || !_sameDay(roomEventTime(previous), at)) {
      out.add(RoomDaySeparator(DateTime(at.year, at.month, at.day)));
      breakRun = true;
    }
    if (!newSinceShown && firstNewSeq != null && e.sequence >= firstNewSeq) {
      out.add(const RoomNewSinceDivider());
      newSinceShown = true;
      breakRun = true;
    }
    final discussion = _discussionOf(e);
    final round = e.activity.roundIndex;
    if (e.kind == 'message.member' && discussion != null && round != null) {
      final last = roundOf[discussion];
      if (round > 0 && last != null && round > last) {
        out.add(RoomRoundDivider(round + 1, discussion));
        breakRun = true;
      }
      if (last == null || round > last) roundOf[discussion] = round;
    }
    final firstOfRun =
        breakRun ||
        previous == null ||
        _speaker(previous) != _speaker(e) ||
        at.difference(roomEventTime(previous)) > runGap;
    final target = targetOf(e);
    out.add(
      RoomMessageEntry(
        event: e,
        body: parseRoomMessageText(e.publicText!),
        member: e.actor.kind == 'user'
            ? null
            : roomMemberForActor(e.actor, members),
        firstOfRun: firstOfRun,
        // Once per run of the same discussion: a speaker's follow-up
        // bubbles answer the same message.
        quote:
            target != null &&
                (firstOfRun || _discussionOf(previous) != discussion)
            ? quoteOf(target)
            : null,
      ),
    );
    breakRun = false;
    if (discussion != null &&
        lastMainOfDiscussion[discussion] == e.eventId &&
        (passes[discussion]?.isNotEmpty ?? false)) {
      out.add(
        RoomPassesEntry(discussion, List.unmodifiable(passes[discussion]!)),
      );
      breakRun = true;
    }
    previous = e;
  }
  return out;
}

// ─── Round panel ─────────────────────────────────────────────────────────────

enum RoomTurnState {
  working,
  needsYou,
  queued,
  passed,
  replied,
  failed,
  stopped,
  noReply,
}

final class RoomRoundRow {
  final HostedGroupMember member;
  final RoomTurnState state;

  /// When the current state started (working elapsed).
  final DateTime? since;
  final String? taskId;
  final RoomApprovalAction? approval;

  /// A human prompt open in the member's own session (clarify question,
  /// approval the driver did not report, or an unreadable wait).
  final RoomMemberPrompt? prompt;

  /// Retry is offered by the server for this task.
  final bool retryOffered;
  final String? reasonCode;

  /// Place among the members still waiting (1 = next). Only set when the
  /// server's serial order makes it known; never guessed.
  final int? queuePosition;

  /// `turn.settled.message_event_id` of a reply, to jump to it.
  final String? replyEventId;

  /// Turn duration: its terminal event minus the previous event of the
  /// same discussion (the driver runs one task per room at a time).
  final Duration? took;

  /// The server deferred the turn (`turn.deferred`) and will retry it.
  final bool deferred;

  /// Live steps of a working local member (read-only ring tail).
  final RoomMemberLive? live;

  const RoomRoundRow({
    required this.member,
    required this.state,
    this.since,
    this.taskId,
    this.approval,
    this.prompt,
    this.retryOffered = false,
    this.reasonCode,
    this.queuePosition,
    this.replyEventId,
    this.took,
    this.deferred = false,
    this.live,
  });
}

/// One finished earlier round of the current discussion.
final class RoomPastRound {
  /// 1-based.
  final int round;
  final List<RoomRoundRow> rows;
  const RoomPastRound({required this.round, required this.rows});
}

final class RoomRoundModel {
  final String discussionId;

  /// 1-based.
  final int round;
  final List<RoomRoundRow> rows;
  final int working;
  final int queued;
  final bool active;

  /// Members expected in this round, when the server's rule makes it
  /// known (the first round answers the user's mentions, or everyone).
  /// Later rounds go to whoever a Bot cites: unknown in advance.
  final int? total;

  /// When the discussion started (the user's message).
  final DateTime? startedAt;

  /// Latest event of the discussion once nothing is running.
  final DateTime? endedAt;

  /// Earlier rounds of the same discussion, oldest first.
  final List<RoomPastRound> previous;

  const RoomRoundModel({
    required this.discussionId,
    required this.round,
    required this.rows,
    required this.working,
    required this.queued,
    required this.active,
    this.total,
    this.startedAt,
    this.endedAt,
    this.previous = const [],
  });

  int get needsYou =>
      rows.where((r) => r.state == RoomTurnState.needsYou).length;
  int get failed => rows.where((r) => r.state == RoomTurnState.failed).length;

  /// Members that replied or passed in this round.
  int get responded => rows
      .where(
        (r) =>
            (r.state == RoomTurnState.replied ||
                r.state == RoomTurnState.passed) &&
            r.inRound,
      )
      .length;
}

extension on RoomRoundRow {
  /// Rows built for the current round carry no marker; rows whose last
  /// event belongs to an earlier round are flagged by [_RoomRoundRowEarlier].
  bool get inRound => this is! _RoomRoundRowEarlier;
}

/// A row whose latest terminal event is from an earlier round (it is shown
/// with that state but does not count toward this round's progress).
final class _RoomRoundRowEarlier extends RoomRoundRow {
  const _RoomRoundRowEarlier({
    required super.member,
    required super.state,
    super.since,
    super.taskId,
    super.reasonCode,
    super.replyEventId,
    super.took,
    super.retryOffered,
    super.deferred,
  });
}

const _turnKinds = {
  'turn.started',
  'turn.settled',
  'turn.failed',
  'turn.cancelled',
  'turn.deferred',
};

RoomTurnState _terminalState(HostedGroupEvent e, {required bool retry}) =>
    switch (e.kind) {
      'turn.settled' =>
        e.activity.passed ? RoomTurnState.passed : RoomTurnState.replied,
      'turn.failed' => RoomTurnState.failed,
      'turn.cancelled' => RoomTurnState.stopped,
      'turn.deferred' => retry ? RoomTurnState.failed : RoomTurnState.queued,
      _ => RoomTurnState.working,
    };

/// Current round of the latest discussion, per member, from `turn.*`
/// events plus `driver_status` (approvals, retries, counts). Returns `null`
/// when the room has no user discussion yet.
///
/// The hosted driver publishes only terminal turn events and runs one task
/// per room at a time, in roster order among the first round's recipients.
/// So while `driver_status.counts.running` says a task runs and no member
/// is known to be working, the first recipient without a terminal event is
/// the one running and the rest wait in that order. Without driver evidence
/// nobody is shown working and no queue position is given.
///
/// [live] (read from local members' sessions) marks a member working even
/// in later rounds, whose responders the log cannot predict.
///
/// Without a driver status, an open `turn.started` counts as working only
/// while the latest activity of that member's turn is fresh at [now]
/// (same window as [BotPresence.workerFreshness]).
RoomRoundModel? deriveRoomRound({
  required List<HostedGroupEvent> events,
  required List<HostedGroupMember> members,
  RoomDriverStatus? driverStatus,
  DateTime? now,
  List<RoomMemberPrompt> memberPrompts = const [],
  Map<String, RoomMemberLive> live = const {},
}) {
  HostedGroupEvent? discussion;
  for (final e in events.reversed) {
    if (e.kind == 'message.user') {
      discussion = e;
      break;
    }
  }
  if (discussion == null) return null;
  var discussionId = discussion.eventId;
  final turns = [
    for (final e in events)
      if (_turnKinds.contains(e.kind) && e.sequence > discussion.sequence) e,
  ];
  if (turns.isNotEmpty &&
      !turns.any((e) => e.activity.discussionId == discussionId)) {
    discussionId = turns.last.activity.discussionId ?? discussionId;
  }
  final current = [
    for (final e in turns)
      if (e.activity.discussionId == null ||
          e.activity.discussionId == discussionId)
        e,
  ];
  var round = 0;
  for (final e in current) {
    final r = e.activity.roundIndex;
    if (r != null && r > round) round = r;
  }
  final startedAt = roomEventTime(discussion);

  /// Start of the turn that ended with [e]: the previous event of the
  /// discussion (serial driver), else the user's message.
  DateTime anchorBefore(int sequence) {
    var at = startedAt;
    for (final e in current) {
      if (e.sequence >= sequence) break;
      at = roomEventTime(e);
    }
    return at;
  }

  final latestAnchor = current.isEmpty
      ? startedAt
      : roomEventTime(current.last);
  Duration? tookOf(HostedGroupEvent e) {
    if (e.kind == 'turn.started' || e.kind == 'turn.deferred') return null;
    final d = roomEventTime(e).difference(anchorBefore(e.sequence));
    return d.isNegative ? null : d;
  }

  final driver = driverStatus;
  final roomWorking = driver?.working ?? false;
  final recipients = resolveRoomRecipients(
    discussion.publicText ?? '',
    members,
  );
  final touched = {
    for (final e in current)
      if (e.activity.memberId != null) e.activity.memberId!,
  };
  final ordered = [
    ...recipients,
    for (final m in members)
      if (!recipients.contains(m) &&
          (touched.contains(m.memberId) || live.containsKey(m.memberId)))
        m,
  ];
  final rows = <RoomRoundRow>[];
  final pending = <int>[]; // indexes of rows with no turn event yet
  for (final member in ordered) {
    HostedGroupEvent? last;
    for (final e in current) {
      if (e.activity.memberId == member.memberId) last = e;
    }
    RoomApprovalAction? approval;
    for (final a in driver?.approvals ?? const <RoomApprovalAction>[]) {
      if (a.memberId == member.memberId) approval = a;
    }
    RoomMemberPrompt? prompt;
    for (final p in memberPrompts) {
      if (p.memberId == member.memberId) {
        prompt = p;
        break;
      }
    }
    final taskId = last?.activity.taskId;
    final retry = taskId != null && (driver?.offersRetry(taskId) ?? false);
    var since = last == null ? null : roomEventTime(last);
    bool turnIsFresh() {
      if (now == null) return true;
      var latest = last!.createdAt;
      for (final e in events) {
        if (e.sequence <= last.sequence) continue;
        final memberId =
            e.activity.memberId ??
            (e.kind == 'message.member' ? e.actor.id : null);
        if (memberId == member.memberId && e.createdAt > latest) {
          latest = e.createdAt;
        }
      }
      final seconds = latest < 1e12 ? latest : latest / 1000;
      return BotPresence.isFreshActivity(seconds, now);
    }

    final memberLive = live[member.memberId];
    RoomTurnState state;
    // A member blocked on a human is waiting for you, never "working".
    if (approval != null || prompt != null) {
      state = RoomTurnState.needsYou;
      since ??= latestAnchor;
    } else if (memberLive != null) {
      state = RoomTurnState.working;
      since = latestAnchor;
    } else {
      switch (last?.kind) {
        case 'turn.started':
          state = roomWorking || (driver == null && turnIsFresh())
              ? RoomTurnState.working
              : RoomTurnState.noReply;
        case null:
          state = roomWorking ? RoomTurnState.queued : RoomTurnState.noReply;
          if (roomWorking) pending.add(rows.length);
        default:
          state = _terminalState(last!, retry: retry);
      }
    }
    final earlier =
        last != null &&
        last.kind != 'turn.started' &&
        (last.activity.roundIndex ?? 0) < round &&
        state != RoomTurnState.needsYou &&
        state != RoomTurnState.working;
    final replyEventId = last?.kind == 'turn.settled' && !last!.activity.passed
        ? last.activity.messageEventId
        : null;
    final took = last == null ? null : tookOf(last);
    final deferred = last?.kind == 'turn.deferred' && !retry;
    rows.add(
      earlier
          ? _RoomRoundRowEarlier(
              member: member,
              state: state,
              since: since,
              taskId: taskId,
              retryOffered: retry,
              reasonCode: last.activity.reasonCode,
              replyEventId: replyEventId,
              took: took,
              deferred: deferred,
            )
          : RoomRoundRow(
              member: member,
              state: state,
              since: since,
              taskId: approval?.taskId ?? taskId,
              approval: approval,
              prompt: prompt,
              retryOffered: retry,
              reasonCode: last?.activity.reasonCode,
              replyEventId: replyEventId,
              took: took,
              deferred: deferred,
              live: memberLive,
            ),
    );
  }
  // Serial driver, first round: the running task is the first recipient
  // without a terminal event, the others wait in roster order.
  final running = driver?.counts['running'] ?? 0;
  final someoneWorks = rows.any(
    (r) =>
        r.state == RoomTurnState.working || r.state == RoomTurnState.needsYou,
  );
  if (round == 0 && pending.isNotEmpty) {
    var position = 0;
    for (final index in pending) {
      final row = rows[index];
      if (!someoneWorks && running > 0 && index == pending.first) {
        rows[index] = RoomRoundRow(
          member: row.member,
          state: RoomTurnState.working,
          since: latestAnchor,
        );
        continue;
      }
      position++;
      rows[index] = RoomRoundRow(
        member: row.member,
        state: RoomTurnState.queued,
        queuePosition: position,
      );
    }
  }
  final previous = <RoomPastRound>[];
  for (var r = 0; r < round; r++) {
    final byMember = <String, HostedGroupEvent>{};
    for (final e in current) {
      final id = e.activity.memberId;
      if (id == null || (e.activity.roundIndex ?? 0) != r) continue;
      if (e.kind == 'turn.started') continue;
      byMember.remove(id);
      byMember[id] = e;
    }
    final pastRows = <RoomRoundRow>[];
    for (final m in members) {
      final e = byMember[m.memberId];
      if (e == null) continue;
      pastRows.add(
        RoomRoundRow(
          member: m,
          state: _terminalState(e, retry: false),
          reasonCode: e.activity.reasonCode,
          replyEventId: e.kind == 'turn.settled' && !e.activity.passed
              ? e.activity.messageEventId
              : null,
          took: tookOf(e),
          deferred: e.kind == 'turn.deferred',
        ),
      );
    }
    if (pastRows.isNotEmpty) {
      previous.add(
        RoomPastRound(round: r + 1, rows: List.unmodifiable(pastRows)),
      );
    }
  }
  final working = rows.where((r) => r.state == RoomTurnState.working).length;
  final queuedRows = rows.where((r) => r.state == RoomTurnState.queued).length;
  final queuedDriver = driver?.counts['queued'] ?? 0;
  final active =
      roomWorking ||
      (driver?.needsUser ?? false) ||
      rows.any(
        (r) =>
            r.state == RoomTurnState.working ||
            r.state == RoomTurnState.needsYou,
      );
  return RoomRoundModel(
    discussionId: discussionId,
    round: round + 1,
    rows: List.unmodifiable(rows),
    working: working,
    queued: queuedDriver > queuedRows ? queuedDriver : queuedRows,
    active: active,
    total: round == 0 ? recipients.length : null,
    startedAt: startedAt,
    endedAt: active ? null : latestAnchor,
    previous: List.unmodifiable(previous),
  );
}

// ─── Activity / threads / files / availability ─────────────────────────────

enum RoomActivityKind { passed, failed, cancelled, deferred, stopRequested }

final class RoomActivityItem {
  final HostedGroupEvent event;
  final RoomActivityKind kind;
  const RoomActivityItem(this.event, this.kind);
  String? get memberId => event.activity.memberId;
}

/// Passes, failures, retries (deferrals) and stops, newest first.
List<RoomActivityItem> roomActivity(List<HostedGroupEvent> events) {
  final out = <RoomActivityItem>[];
  for (final e in events) {
    final kind = switch (e.kind) {
      'turn.settled' when e.activity.passed => RoomActivityKind.passed,
      'turn.failed' => RoomActivityKind.failed,
      'turn.cancelled' => RoomActivityKind.cancelled,
      'turn.deferred' => RoomActivityKind.deferred,
      'room.stop_requested' => RoomActivityKind.stopRequested,
      _ => null,
    };
    if (kind != null) out.add(RoomActivityItem(e, kind));
  }
  return out.reversed.toList(growable: false);
}

final class RoomThreadInfo {
  final String threadId;
  final HostedGroupEvent root;
  final int messages;
  final HostedGroupEvent latest;
  const RoomThreadInfo({
    required this.threadId,
    required this.root,
    required this.messages,
    required this.latest,
  });
}

/// Threads with at least one reply, most recent first.
List<RoomThreadInfo> roomThreads(List<HostedGroupEvent> events) {
  final byThread = <String, List<HostedGroupEvent>>{};
  for (final e in events) {
    if (e.publicText == null || e.threadId == null) continue;
    byThread.putIfAbsent(e.threadId!, () => []).add(e);
  }
  final out = [
    for (final entry in byThread.entries)
      if (entry.value.length > 1)
        RoomThreadInfo(
          threadId: entry.key,
          root: entry.value.first,
          messages: entry.value.length,
          latest: entry.value.last,
        ),
  ];
  out.sort((a, b) => b.latest.sequence.compareTo(a.latest.sequence));
  return out;
}

/// Every file of the room, newest message first: the files a message
/// names by path, then the files of its `attachments` manifest (the room's
/// own store) in manifest order, as the message shows them. The store has
/// no list method upstream (Hermes Desktop never calls one,
/// `canonical-group-history.test.tsx`): its files are the manifests of the
/// room log.
List<({RoomAttachmentRef ref, HostedGroupEvent event})> roomFiles(
  List<HostedGroupEvent> events,
) {
  final out = <({RoomAttachmentRef ref, HostedGroupEvent event})>[];
  for (final e in events.reversed) {
    final text = e.publicText;
    if (text == null) continue;
    for (final ref in parseRoomMessageText(text).attachments) {
      out.add((ref: ref, event: e));
    }
    for (final file in e.attachments) {
      out.add((ref: RoomAttachmentRef.stored(e.eventId, file), event: e));
    }
  }
  return out;
}

/// Members the server last reported as unavailable (`member.unavailable`
/// newer than any later turn/message of that member).
Set<String> roomUnavailableMembers(List<HostedGroupEvent> events) {
  final latestUnavailable = <String, int>{};
  final latestAlive = <String, int>{};
  for (final e in events) {
    final memberId =
        e.activity.memberId ?? (e.kind == 'message.member' ? e.actor.id : null);
    if (memberId == null) continue;
    if (e.kind == 'member.unavailable') {
      latestUnavailable[memberId] = e.sequence;
    } else if (e.kind == 'message.member' || e.kind == 'turn.started') {
      latestAlive[memberId] = e.sequence;
    }
  }
  return {
    for (final entry in latestUnavailable.entries)
      if ((latestAlive[entry.key] ?? 0) < entry.value) entry.key,
  };
}
