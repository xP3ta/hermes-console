import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/ui/room/room_gateway.dart';
import 'package:hermes_android/core/bots/ui/room/room_prefs.dart';
import 'package:hermes_android/core/bots/ui/room/room_screen.dart';
import 'package:hermes_android/core/design/glass_strip.dart';
import 'package:hermes_android/core/models/hosted_groups.dart';
import 'package:hermes_android/core/theme/app_theme.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/frosted_backdrop.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

import '../../support/inter_font.dart';
import 'room_fixtures.dart';

/// The owner (QA 1.4.0, room «prueba» on the Fold's cover screen): a room's
/// header was an opaque dark band with a hard edge above «Hoy», while a
/// normal chat scrolled behind the translucent header of the composer's
/// glass. A room's header takes exactly the chat's treatment: the same
/// strip, the same fade and the same blur policy. solido-1459 (the owner: solid
/// surfaces like the official app, the same on every phone): that treatment
/// is now the solid band, the page colour opaque down to the header's
/// extent and then its fade, with no blur, for a chat and a room alike.
final class _FakeTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => true;
  @override
  int get tick => 0;
}

final class _Gateway implements RoomGateway {
  final HostedGroupRoom room;
  final HostedGroupLogPage log;
  _Gateway(this.room, this.log);

  @override
  Future<HostedGroupWorkspaceReadback> read(HostedGroupRoom room) async =>
      HostedGroupWorkspaceReadback(
        room: this.room,
        log: log,
        capabilityGeneration: 1,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pump(WidgetTester tester, {double width = 412}) async {
  tester.view.devicePixelRatio = 2.625;
  tester.view.physicalSize = Size(width * 2.625, 915 * 2.625);
  tester.view.padding = const FakeViewPadding(top: 63, bottom: 55);
  tester.view.viewPadding = const FakeViewPadding(top: 63, bottom: 55);
  addTearDown(tester.view.reset);
  final seq = EventSeq();
  final events = <Map<String, dynamic>>[];
  for (var i = 0; i < 8; i++) {
    final u = seq.user('question $i', thread: 't$i', id: 'user-$i');
    events
      ..add(u)
      ..add(
        seq.member(
          'm-builder',
          'builder',
          'answer $i\n\nline two',
          u['event_id'] as String,
          thread: 't$i',
        ),
      );
  }
  final log = buildLog(events);
  final room = buildRoom(latestSeq: log.latestSeq, name: 'prueba');
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      locale: const Locale('es'),
      theme: AppTheme.hermesRedDark,
      home: RoomScreen(
        room: room,
        log: log,
        gateway: _Gateway(room, log),
        capabilities: const RoomCapabilities(canSend: true),
        profileFor: (_) => null,
        prefs: MemoryRoomPrefs(),
        pollTimer: (_, _) => _FakeTimer(),
        clock: () => DateTime.fromMillisecondsSinceEpoch(1790000400 * 1000),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder get _header => find.byKey(const ValueKey('room-header-bar'));

/// barra-1463 (T3): what paints behind the header, the band and the card.
ChatHeaderBandPainter _scrim(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find.descendant(
                of: _header,
                matching: find.byKey(const ValueKey('floating-header-scrim')),
              ),
            )
            .painter!
        as ChatHeaderBandPainter;

void main() {
  // barra-1463 tramo 12 (the owner): a room's header is the chat's header of
  // tramo 11: the room's logo and name in one plain line between the
  // capsules; no title pill. L2 (the owner, 04-dic): at the start, not centred.
  for (final width in const [280.0, 340.0, 390.0]) {
    testWidgets('tramo 12, ${width.toInt()} dp: the room\'s name is a plain '
        'line at the start with its logo; no pill', (tester) async {
      await _pump(tester, width: width);
      expect(tester.takeException(), isNull);
      final title = find.descendant(
        of: _header,
        matching: find.byKey(const ValueKey('chat-header-title')),
      );
      expect(title, findsOneWidget);
      final text = tester.widget<Text>(title);
      expect(text.data!.toLowerCase(), 'prueba');
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      expect(text.style!.fontSize, 15);
      final rect = tester.getRect(title);
      // Tramo 12 (the owner, correction): the room's logo (its members' faces)
      // stays, in one centred line with its name; no pill.
      final logo = find.descendant(
        of: _header,
        matching: find.byKey(const ValueKey('chat-header-title-logo')),
      );
      expect(logo, findsOneWidget);
      expect(tester.getRect(logo).right, lessThanOrEqualTo(rect.left));
      final line = tester.getRect(
        find.descendant(
          of: _header,
          matching: find.byKey(const ValueKey('chat-header-title-line')),
        ),
      );
      // L2 (the owner, 04-dic, T3 on the Fold): at the start, after the menu's
      // capsule (or its margin, with no button there), not centred.
      final start = find.descendant(
        of: _header,
        matching: find.byKey(const ValueKey('floating-header-capsule-start')),
      );
      final startEdge = start.evaluate().isEmpty
          ? FloatingChatHeader.capsuleMargin + FloatingChatHeader.titleGap
          : tester.getRect(start).right + FloatingChatHeader.titleGap;
      expect(line.left, closeTo(startEdge, 1));
      for (final end in ['start', 'end']) {
        final capsule = find.descendant(
          of: _header,
          matching: find.byKey(ValueKey('floating-header-capsule-$end')),
        );
        if (capsule.evaluate().isEmpty) continue;
        expect(line.overlaps(tester.getRect(capsule)), isFalse, reason: end);
      }
      // Negatives: no title pill (no island at rest) and no face slot.
      for (final key in ['island', 'floating-header-faces']) {
        expect(
          find.descendant(of: _header, matching: find.byKey(ValueKey(key))),
          findsNothing,
          reason: key,
        );
      }
    });
  }

  setUpAll(loadInterFont);
  tearDown(() {
    FrostedBackdropPolicy.blurAllowed.value = true;
    FrostedBackdropPolicy.reducedPerformance.value = false;
  });

  group('room header: the same glass as a normal chat', () {
    testWidgets('solido-1459: the header is the chat\'s strip with the same '
        'solid band as a chat, its fade below, and no blur', (tester) async {
      await _pump(tester);
      expect(tester.takeException(), isNull);
      final header = tester.widget<FloatingChatHeader>(_header);
      // The chat's own configuration (chat_screen.dart builds its header
      // with `glass: true` and the chat priority).
      expect(header.glass, isTrue, reason: 'a room header is not glass');
      expect(header.glassPriority, FloatingChatHeader.chatGlassPriority);
      expect(
        find.ancestor(of: _header, matching: find.byType(HermesGlassStrip)),
        findsNothing,
      );
      expect(
        find.descendant(of: _header, matching: find.byType(HermesGlassStrip)),
        findsOneWidget,
      );
      // barra-1463 (T3): the chat's opaque band, the theme's surface, down to
      // the header's extent; below it only the card's corners, no fade.
      final scrim = _scrim(tester);
      expect(
        scrim.color,
        FloatingChatHeader.bandColor(AppTheme.hermesRedDark.hermes),
      );
      expect(scrim.color.a, 1);
      final height = tester
          .getRect(
            find.descendant(
              of: _header,
              matching: find.byKey(const ValueKey('floating-header-scrim')),
            ),
          )
          .height;
      // L2 (the owner, 04-dic): the card's edge goes up to the row; the notice
      // lane under it is the card's.
      expect(
        scrim.extent,
        closeTo(
          height -
              FloatingChatHeader.scrimTail -
              (FloatingChatHeader.heightFor(TextScaler.noScaling) -
                  FloatingChatHeader.rowHeight),
          0.001,
        ),
      );
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('the transcript runs under the header region', (tester) async {
      await _pump(tester);
      final transcript = tester.getRect(
        find.byKey(const ValueKey('room-transcript')),
      );
      final header = tester.getRect(
        find.descendant(
          of: _header,
          matching: find.byKey(const ValueKey('floating-header')),
        ),
      );
      expect(transcript.top, lessThanOrEqualTo(header.top + 0.5));
      expect(transcript.bottom, greaterThan(header.bottom));
    });

    // Control: the blur policy is the chat's. Where the device does not
    // blur, the chat's header falls back to the solid header, and so does
    // the room's.
    testWidgets('control: a device that does not blur keeps the solid '
        'header, as a chat does', (tester) async {
      FrostedBackdropPolicy.blurAllowed.value = false;
      await _pump(tester);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      expect(_scrim(tester).color.a, 1);
    });
  });
}
