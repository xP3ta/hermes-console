// A room's team settings (`groups.context`): who answers a message that
// names no one (everyone, a lead who hands the work out, or Hermes' own
// pick when the gateway offers `auto`), what the room is for, and the notes
// every member's turn carries.
//
// Copied from ccode `src/rooms/RoomSettings.tsx::TeamDialog` and the rules of
// `src/hermes/rooms.ts` (`contextProblem`, `routingValue`), which follow
// Hermes Desktop 0.23.4 `canonical-group-room-settings.tsx` and
// `canonical-group-lead.tsx`. A refusal stays on the page with what was
// typed, to fix and save again; the same save retried keeps its event id so
// Hermes answers the first write again (`hosted_room_context.py`).
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../models/hosted_group_context.dart';
import '../../../models/hosted_groups.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/hermes_tokens.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/form_page.dart';
import 'room_widgets.dart' show RoomProfileResolver, roomSpeakerName;

/// The routing picker's value: everyone, auto, or one member as lead
/// (prefixed: a member id may be "auto"). ccode `routingValue`.
String roomRoutingValue(RoomRouting? routing, String leadMemberId) =>
    routing == RoomRouting.lead && leadMemberId.isNotEmpty
    ? 'member:$leadMemberId'
    : routing == RoomRouting.auto
    ? 'auto'
    : 'everyone';

/// ccode `fromRoutingValue`.
({RoomRouting routing, String lead}) roomRoutingFromValue(String value) =>
    value.startsWith('member:')
    ? (routing: RoomRouting.lead, lead: value.substring('member:'.length))
    : (
        routing: value == 'auto' ? RoomRouting.auto : RoomRouting.everyone,
        lead: '',
      );

/// The l10n text of a [RoomContextProblem].
String roomContextProblemText(Strings s, RoomContextProblem problem) =>
    switch (problem) {
      RoomContextProblem.purposeTooLong => s.roomCtxErrPurpose,
      RoomContextProblem.notesTooLong => s.roomCtxErrNotes,
      RoomContextProblem.leadMissing => s.roomCtxErrLead,
      RoomContextProblem.routingUnsupported => s.roomCtxErrNoRouting,
    };

/// A fresh `event_id` for a settings write: a valid hosted-room identifier
/// (`[A-Za-z0-9][A-Za-z0-9._:-]*`, at most 128).
String newRoomContextEventId([Random? random]) {
  final rng = random ?? Random.secure();
  final hex = List<String>.generate(
    16,
    (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  return 'ctx-$hex';
}

/// What the page sends: the same fields `TuiGatewayClient.setGroupContext`
/// takes. [routing] null keeps the room's routing and lead.
typedef RoomTeamSave = ({
  String eventId,
  String purpose,
  String notes,
  RoomRouting? routing,
  String? leadMemberId,
});

/// Opens the team settings of [room]. [load] reads them (`groups.state`);
/// [onSave] null: this Hermes lists no `groups.context`, the page only
/// shows them. Resolves true when a save went through.
Future<bool> showRoomTeamSettingsSheet(
  BuildContext context, {
  required HostedGroupRoom room,
  required Future<HostedGroupStateRead> Function() load,
  required RoomProfileResolver profileFor,
  required Future<void> Function(RoomTeamSave save)? onSave,
  List<String>? routingModes,
}) async {
  final saved = await pushHermesFormPage<bool>(
    context,
    name: 'room-team-settings',
    builder: (_) => RoomTeamSettingsPage(
      room: room,
      load: load,
      profileFor: profileFor,
      onSave: onSave,
      routingModes: routingModes,
    ),
  );
  return saved ?? false;
}

class RoomTeamSettingsPage extends StatefulWidget {
  final HostedGroupRoom room;
  final Future<HostedGroupStateRead> Function() load;
  final RoomProfileResolver profileFor;
  final Future<void> Function(RoomTeamSave save)? onSave;

  /// `driver_status.routing_modes` of the room as last read; null on older
  /// gateways (everyone and lead only).
  final List<String>? routingModes;

  const RoomTeamSettingsPage({
    super.key,
    required this.room,
    required this.load,
    required this.profileFor,
    required this.onSave,
    this.routingModes,
  });

  @override
  State<RoomTeamSettingsPage> createState() => _RoomTeamSettingsPageState();
}

class _RoomTeamSettingsPageState extends State<RoomTeamSettingsPage> {
  final TextEditingController _purpose = TextEditingController();
  final TextEditingController _notes = TextEditingController();

  /// Null while loading, or when the read failed ([_loadFailed]).
  RoomContext? _context;
  bool _loaded = false;
  bool _loadFailed = false;

  /// `driver_status.routing_modes` from the read, else the room's last one.
  List<String>? _routingModes;

  /// Picker value; null: the room's routing is one Console does not know,
  /// and an untouched picker sends no routing (keeps it).
  String? _route;

  /// The person picked a routing. Until then none is sent: the room keeps
  /// its own (`GroupsContextParams`: an omitted routing keeps it; ccode
  /// sends one only when the room's context carries it).
  bool _routeTouched = false;
  bool _dirty = false;

  /// The read is filling the fields: not the person typing.
  bool _applying = false;
  bool _busy = false;
  bool _failed = false;

  /// The last save attempted and its event id: the same content saved again
  /// (after a timeout) reuses the id; an edit makes a new one.
  String? _attemptKey;
  String? _attemptId;

  @override
  void initState() {
    super.initState();
    _routingModes = widget.routingModes;
    _purpose.addListener(_touch);
    _notes.addListener(_touch);
    _read();
  }

  Future<void> _read() async {
    try {
      final read = await widget.load();
      if (!mounted) return;
      final context = read.context;
      if (context != null && !_dirty) {
        _applying = true;
        _purpose.text = context.purpose;
        _notes.text = context.notes;
        _applying = false;
      }
      setState(() {
        _loaded = true;
        _context = context;
        _routingModes = read.driverStatus?.routingModes ?? _routingModes;
        if (context != null && !_dirty) {
          _route = context.routing == null
              ? null
              : roomRoutingValue(context.routing, context.leadMemberId);
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loaded = true;
          _loadFailed = true;
        });
      }
    }
  }

  void _touch() {
    if (_applying || !_loaded || _context == null) return;
    setState(() {
      _dirty = true;
      _failed = false;
    });
  }

  @override
  void dispose() {
    _purpose.dispose();
    _notes.dispose();
    super.dispose();
  }

  bool get _auto =>
      (_routingModes ?? const []).contains(RoomRouting.auto.wire) ||
      _context?.routing == RoomRouting.auto;

  /// The routing to send: the picker's, once touched.
  ({RoomRouting routing, String lead})? get _picked {
    final route = _route;
    if (route == null || !_routeTouched) return null;
    return roomRoutingFromValue(route);
  }

  RoomContextProblem? get _problem {
    final picked = _picked;
    return roomContextProblem(
      purpose: _purpose.text,
      notes: _notes.text,
      routing: picked?.routing,
      leadMemberId: picked?.lead,
      seatedMemberIds: [for (final m in widget.room.members) m.memberId],
      acceptedRoutings: _routingModes,
    );
  }

  Future<void> _save() async {
    final save = widget.onSave;
    if (save == null || _busy || _problem != null) return;
    final picked = _picked;
    final key = jsonEncode([
      _purpose.text,
      _notes.text,
      picked?.routing.wire,
      picked?.lead,
    ]);
    if (_attemptKey != key) {
      _attemptKey = key;
      _attemptId = newRoomContextEventId();
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await save((
        eventId: _attemptId!,
        purpose: _purpose.text,
        notes: _notes.text,
        routing: picked?.routing,
        leadMemberId: picked?.routing == RoomRouting.lead ? picked!.lead : null,
      ));
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  String _memberName(HostedGroupMember member) =>
      roomSpeakerName(member, null, widget.profileFor(member));

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final context_ = _context;
    final canEdit = widget.onSave != null && context_ != null;
    final problem = canEdit ? _problem : null;
    final route = _route;
    final picked = route == null ? null : roomRoutingFromValue(route);
    final notesBytes = utf8.encode(normalizeRoomNotes(_notes.text)).length;
    final hintStyle = TextStyle(
      fontSize: HermesType.supportSize,
      color: colors.textSecondary,
    );
    final List<Widget> children;
    if (!_loaded) {
      children = const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: HermesSpace.x8),
          child: Center(child: ConsoleLoader.medium()),
        ),
      ];
    } else if (_loadFailed) {
      children = [
        Text(
          s.roomActionFailed,
          key: const ValueKey('room-team-load-failed'),
          style: hintStyle,
        ),
      ];
    } else if (context_ == null) {
      children = [
        Text(
          s.roomCtxUnavailable,
          key: const ValueKey('room-team-unavailable'),
          style: hintStyle,
        ),
      ];
    } else {
      final routeHint = switch (picked?.routing) {
        RoomRouting.lead => s.roomCtxLeadHint,
        RoomRouting.auto => s.roomCtxAutoHint,
        _ => s.roomCtxEveryoneHint,
      };
      Widget option(String value, String label) => RadioListTile<String>(
        key: ValueKey('room-team-route-$value'),
        value: value,
        // ignore: deprecated_member_use
        groupValue: route,
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(label),
        // ignore: deprecated_member_use
        onChanged: !canEdit || _busy
            ? null
            : (next) {
                if (next == null) return;
                setState(() {
                  _route = next;
                  _routeTouched = true;
                  _dirty = true;
                  _failed = false;
                });
              },
      );
      children = [
        Text(
          s.roomCtxRouting,
          style: TextStyle(
            fontSize: HermesType.valueSize,
            fontWeight: FontWeight.w600,
            color: colors.textSecondary,
          ),
        ),
        option('everyone', s.roomCtxRoutingEveryone),
        if (_auto || route == 'auto') option('auto', s.roomCtxRoutingAuto),
        for (final member in widget.room.members)
          option(
            'member:${member.memberId}',
            s.roomCtxRoutingLead(_memberName(member)),
          ),
        Text(routeHint, key: const ValueKey('room-team-route-hint'), style: hintStyle),
        const SizedBox(height: 18),
        TextField(
          key: const ValueKey('room-team-purpose'),
          controller: _purpose,
          enabled: canEdit && !_busy,
          minLines: 1,
          maxLines: 3,
          maxLength: roomPurposeMaxChars,
          decoration: InputDecoration(
            labelText: s.roomCtxPurpose,
            hintText: s.roomCtxPurposeHint,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('room-team-notes'),
          controller: _notes,
          enabled: canEdit && !_busy,
          minLines: 4,
          maxLines: 12,
          decoration: InputDecoration(
            labelText: s.roomCtxNotes,
            hintText: s.roomCtxNotesHint,
            counterText: s.roomCtxBytes(notesBytes, roomNotesMaxBytes),
            counterStyle: TextStyle(
              color: notesBytes > roomNotesMaxBytes
                  ? colors.error
                  : colors.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(s.roomCtxNextMessage, style: hintStyle),
        if (problem != null) ...[
          const SizedBox(height: 10),
          Text(
            roomContextProblemText(s, problem),
            key: const ValueKey('room-team-problem'),
            style: TextStyle(
              fontSize: HermesType.supportSize,
              color: colors.error,
            ),
          ),
        ],
        if (_failed) ...[
          const SizedBox(height: 10),
          Text(
            s.roomActionFailed,
            key: const ValueKey('room-team-save-failed'),
            style: TextStyle(
              fontSize: HermesType.supportSize,
              color: colors.error,
            ),
          ),
        ],
      ];
    }
    return HermesFormPage(
      bodyKey: const ValueKey('room-team-settings'),
      title: s.roomCtxTitle,
      submitLabel: s.roomSave,
      submitKey: const ValueKey('room-team-save'),
      onSubmit: canEdit && _dirty && problem == null && !_busy ? _save : null,
      dirty: _dirty,
      busy: _busy,
      children: children,
    );
  }
}
