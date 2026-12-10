import 'dart:math' as math;

import 'package:hermes_android/core/design/hicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin,
        RenderProxyBox;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../design/gel_surface.dart';
import '../design/glass_strip.dart';
import '../models/activity_snapshot.dart';
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart';
import '../theme/theme_contrast.dart';
import '../utils/responsive.dart';
import 'workspace/chat_workspace_host.dart' show chatWorkspaceWindowWidth;
import 'island.dart';

/// How a room's one status line reads. The island turns it into its dot.
enum FloatingHeaderTone {
  /// Nothing live.
  idle,

  /// Someone works.
  working,

  /// Needs you.
  waiting,

  /// No connection.
  offline,
}

extension FloatingHeaderToneIsland on FloatingHeaderTone {
  IslandStatus get islandStatus => switch (this) {
    FloatingHeaderTone.idle => IslandStatus.idle,
    FloatingHeaderTone.working => IslandStatus.working,
    FloatingHeaderTone.waiting => IslandStatus.needsYou,
    FloatingHeaderTone.offline => IslandStatus.offline,
  };
}

/// Where the chat header's title goes (tramo 11, the owner decides with the APK
/// in his hand): centred on the screen, at the start after the menu's
/// capsule, or not drawn (a screen reader still hears it).
enum ChatHeaderTitlePlacement { centered, afterMenu, hidden }

/// L2 (the owner, 04-dic, T3 on the Fold): the chat's connection, said in words
/// under its title.
enum ChatHeaderConnection { online, reconnecting, offline }

/// The words of [connection] under the title: «En línea», «Reconectando…»,
/// «Sin conexión».
String chatHeaderConnectionWord(Strings s, ChatHeaderConnection connection) =>
    switch (connection) {
      ChatHeaderConnection.online => s.chatHeaderOnline,
      ChatHeaderConnection.reconnecting => s.islandReconnecting,
      ChatHeaderConnection.offline => s.fh1215Offline,
    };

/// L11 (the owner, 05-dic: T3's «proyecto · entorno», v73 móvil 3): where the
/// chat works, under its title, only for a folder that is a git
/// repository. A touch opens what [onTap] says (the chat's «Cambios»).
@immutable
class ChatHeaderPlace {
  const ChatHeaderPlace({
    required this.folder,
    required this.onTap,
    this.branch,
  });

  /// The folder's own name.
  final String folder;

  /// Null when detached or unknown: the folder alone, never a guess.
  final String? branch;
  final VoidCallback onTap;
}

/// What the header's mascot slot shows. Integration seam: the mascot engine
/// (review/1215-mascot) maps it to `MascotSprite` / `MascotCluster`.
enum HeaderMascotState { idle, thinking, working, speaking, waiting, offline }

/// One request for the header's mascot slot.
@immutable
class HeaderMascotRequest {
  const HeaderMascotRequest({
    required this.identity,
    required this.state,
    this.members = const [],
    this.memberStates = const [],
    this.activity,
    this.error = false,
    this.justFinished = false,
    this.name,
    this.size = FloatingChatHeader.faceSize,
    this.originalFace = false,
    this.still = false,
  });

  /// Draw the still pose: a copy of the face outside the header (the
  /// answers' small face) never moves (barra-1463).
  final bool still;

  /// Profile or bot name (plain chat, bot chat); the room id in rooms.
  final String identity;
  final HeaderMascotState state;

  /// Rooms: the member identities, in cluster order. Empty elsewhere.
  final List<String> members;

  /// Rooms: each member's own state, parallel to [members]. Missing
  /// entries fall back to [state].
  final List<HeaderMascotState> memberStates;

  /// Chats: what is live now, so the engine can tell a tool from thinking
  /// and a pending permission from a running step. [state] still owns
  /// offline.
  final ActivitySnapshot? activity;

  /// The last turn failed.
  final bool error;

  /// The short "just finished" window after a turn.
  final bool justFinished;

  /// Screen-reader name; defaults to [identity].
  final String? name;
  final double size;

  /// The header's `faces` are this identity's ORIGINAL face (QA 9493): a
  /// bot's own face, a profile's custom avatar or companion. The header then
  /// shows them as they are and never asks the mascot builder, which could
  /// only draw a sprite nobody chose.
  final bool originalFace;

  bool get isRoom => members.isNotEmpty;

  /// Whether the header keeps its own `faces`. A room always does: its
  /// members are known bots, drawn with the same faces as the round sheet.
  bool get keepsOriginalFace => originalFace || isRoom;
}

typedef HeaderMascotBuilder =
    Widget Function(BuildContext context, HeaderMascotRequest request);

/// fh1215 seam: provide a [HeaderMascotBuilder] above the chat screens to
/// replace the header's default face (living bot face, companion, member
/// cluster) without touching the header layout. Absent, the default stays.
class HeaderMascotScope extends InheritedWidget {
  const HeaderMascotScope({
    required this.builder,
    required super.child,
    super.key,
  });

  final HeaderMascotBuilder builder;

  static HeaderMascotBuilder? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeaderMascotScope>()?.builder;

  @override
  bool updateShouldNotify(HeaderMascotScope oldWidget) =>
      builder != oldWidget.builder;
}

/// Floating chat header of every chat surface (1.2.15): plain chats, bot
/// chats and rooms.
///
/// No app bar band: the transcript scrolls UNDER it. A round button on the
/// left (back or menu), an optional round button on the right and, in the
/// centre, the ISLAND with the face standing on its top edge: the pixel-art
/// companion, the bot's own face or a room's members, always still, fully
/// below the status bar. Behind them, T3's header (barra-1463, the owner): an
/// opaque band of the theme's surface ([bandColor]) down to the header's
/// extent, and the transcript below it in T3's card, its top corners
/// rounded [panelRadius] and, split ([splitsAround]), [splitInset] off the
/// edges ([ChatHeaderBandPainter]). No fade: the text is cut by the card's
/// edge.
///
/// [glass] (Vistas v3) puts the pieces in one [HermesGlassStrip]; since
/// solido-1459 it never frosts, and the band behind is the same.
///
/// With [trailingSecondary] the right-hand side holds two round buttons,
/// apart (Vistas v3: [Vistas] [Ajustes]), and the island is centred between
/// the left button and them, never touching either.
///
/// [compact] (the keyboard up on a short window) is one thin row: no face,
/// the island and the buttons at the top.
///
/// The island's top edge never moves: at rest it is a small pill, and an
/// event makes it grow downwards and sideways, so the face stays where it
/// is. The header's extent ([insetFor]) is that of an island showing an
/// event and never depends on what the island says, so a turn starting or
/// ending never moves the transcript. With a [title], the island says its
/// events and notices in the lane under the row, inside that extent.
class FloatingChatHeader extends StatelessWidget {
  const FloatingChatHeader({
    required this.faces,
    required this.pill,
    this.leading,
    this.trailing,
    this.trailingSecondary,
    this.mascot,
    this.headerMascotBuilder,
    this.compact = false,
    this.title,
    this.titleStatus,
    this.titlePlace,
    this.titlePlacement,
    this.titleLogo,
    this.titleTrailing,
    this.titleSemanticsLabel,
    this.overlap = faceOverlap,
    this.faceHidden = false,
    this.faceHalo,
    this.glass = false,
    this.glassPriority = chatGlassPriority,
    this.lane,
    super.key,
  });

  /// L14 (the owner, 05-dic): a chat that keeps its notice lane only while the
  /// lane says something. Null (rooms, threads): the lane is always kept
  /// ([insetFor]), as since v71 C.
  final FloatingHeaderLane? lane;

  /// The pieces frosted as one strip ([HermesGlassStrip]) over the soft
  /// fade, rather than solid over a solid band.
  final bool glass;

  /// Of the header strips on screen only the highest blurs
  /// (`FrostedZone.top`). A chat's outranks a list's (`HermesAppBar`, 0):
  /// on the open Fold, the list and the chat side by side, the chat's
  /// frosts and the list's keeps the chrome of before (REVIEW-Q9-VISTAS3
  /// P2).
  final int glassPriority;

  /// A chat header's [glassPriority].
  static const int chatGlassPriority = 1;

  /// The face has gone down into the voice capsule (135 v2), which draws
  /// its own: the one standing on the island fades out, and its room stays
  /// so the island's top edge does not move. It comes back when the capsule
  /// is minimized or the voice ends.
  final bool faceHidden;

  /// Voz inline: the halo drawn behind the face (the voice's orb). It is
  /// laid around the face without taking room, so the face, the island and
  /// the side buttons keep their places with or without it.
  final Widget? faceHalo;

  /// How far [faces] reach below the island's top edge: [faceOverlap] for a
  /// chat's face, [roomFaceOverlap] for a room's cluster. The island's top
  /// edge is the same with either.
  final double overlap;

  /// One thin row: no face above the island ([heightFor] with `compact`).
  final bool compact;

  /// Tramo 11 (the owner, final): the chat's header is a title, centred on the
  /// screen, between two capsules: the menu on the left, the panel and ⋯ on
  /// the right. No face and no island at rest; [pill] (an island with
  /// `restHidden`) only says the events and notices, in the top lane.
  /// Null: the row of v46 A (rooms, threads).
  final String? title;

  /// L2 (the owner, 04-dic): the connection said under [title] («En línea»,
  /// «Reconectando…», «Sin conexión»). Null: the title alone (rooms,
  /// threads, where nothing says the connection).
  final ChatHeaderConnection? titleStatus;

  /// L11 (v73 móvil 3): where the chat works, under [title]
  /// («console-150 · ⎇ integ3»); replaces «En línea» while connected to a
  /// repository, and a touch on the title opens it when nothing else answers
  /// there. Null: no repository, shows [titleStatus].
  final ChatHeaderPlace? titlePlace;

  /// Tramo 12 (the owner): the agent's (or the room's) logo, in one line with
  /// [title], before it; never cropped, the text gives way. Null: the
  /// title alone (the main chat: no logo, no sprite).
  final Widget? titleLogo;

  /// After the title, in its line (tramo 12): what the pill at rest said
  /// after the name (a room's clock of who replies). Never cropped.
  final Widget? titleTrailing;

  /// What a screen reader hears for the title: what the island at rest
  /// said (a room's name and state). Null: the title.
  final String? titleSemanticsLabel;

  /// The logo's height beside the title.
  static const double titleLogoSize = HermesSpace.x6;

  /// Between the logo and the title.
  static const double titleLogoGap = HermesSpace.x2;

  /// Where [title] goes; null: [defaultTitlePlacement]. Only tests set it:
  /// the app follows the one point of change.
  final ChatHeaderTitlePlacement? titlePlacement;

  /// THE one point of change for where the chat's title goes (tramo 11).
  /// L2 (the owner, 04-dic, T3 on the Fold): at the start, after the menu, with
  /// the connection under it. It replaces the centred title.
  static const ChatHeaderTitlePlacement defaultTitlePlacement =
      ChatHeaderTitlePlacement.afterMenu;

  /// Between the menu's capsule and a title placed after it.
  static const double titleGap = HermesSpace.x2;

  /// The left capsule (the menu): one target and its insets, 48 dp.
  static const double menuCapsuleWidth = capsuleHeight + 2 * capsuleInset;

  /// A capsule of buttons (tramo 11): 44 dp tall, fully rounded, its
  /// targets 44 dp, its icons 22.
  static const double capsuleHeight = HermesSize.iconButton;
  static const double capsuleIconSize = 22;

  /// From the screen's edge to a capsule.
  static const double capsuleMargin = 10;

  /// Between a capsule's border and its first or last target.
  static const double capsuleInset = 2;

  /// The right capsule (panel and ⋯): two targets and its insets, 92 dp.
  static const double pairCapsuleWidth = 2 * capsuleHeight + 2 * capsuleInset;

  /// The title keeps this much free on each side: the right capsule's width
  /// and its margin, so it never steps on either capsule.
  static const double titleSideRoom = capsuleMargin + pairCapsuleWidth;

  /// The title: one line, 15 sp semibold.
  static const double titleFontSize = 15;

  /// The face (chat, bot) or overlapping cluster (room) that stands on the
  /// island, up to [faceSize] tall. Shown unless a mascot builder takes the
  /// slot. An empty box leaves the island with nothing on it.
  final Widget faces;

  /// What the mascot slot should show; with no [mascot] the slot always
  /// shows [faces].
  final HeaderMascotRequest? mascot;

  /// Overrides the [HeaderMascotScope] builder for this header.
  final HeaderMascotBuilder? headerMascotBuilder;

  /// The island (a `ChatIsland`). It finds the room it must leave above
  /// itself for the face through [IslandHeadroom].
  final Widget pill;
  final Widget? leading;
  final Widget? trailing;

  /// A second round button left of [trailing], apart from it (Vistas v3:
  /// «Vistas» beside «Ajustes»). The island keeps the centre: the same room
  /// is left on both sides.
  final Widget? trailingSecondary;

  /// How tall the face on the island is.
  static const double faceSize = 48;

  /// How far a chat's face reaches below the island's top edge. The face
  /// (the mascot, a bot's own face) is perched ON the pill, centred, its
  /// base overlapping the pill's top edge by this much, with no air between
  /// them (the owner, APK 9801: «apoyado»). The pill keeps the same room above
  /// its line ([IslandMetrics.faceReach]), so it never covers the text.
  static const double faceOverlap = IslandMetrics.faceReach;

  /// How far a room's faces reach below the island's top edge: the round
  /// members' faces of the cluster sit on it, a little into its edge, as
  /// the room's header has always drawn them.
  static const double roomFaceOverlap = 3;
  static const double buttonSize = HermesSize.iconButton;

  /// barra-1463 ronda 2 (the owner, v46 A): the header is ONE row, as T3's
  /// AndroidScreenHeader: the island as tall as an event and a little air
  /// above and below it, 56 dp. Its height never depends on what the
  /// island says.
  ///
  /// Tramo 10 (the owner, the 14065 on his phone: «se ve pequeña»): 64 dp, an
  /// event's 48 and 8 dp of air above and below.
  static const double rowHeight =
      IslandMetrics.eventHeight + 2 * HermesSpace.x2;

  /// Ronda 150 (the owner, v71 C): the notice lane's top edge, from the
  /// header's top below the status bar: under the row, where the capsules'
  /// 48 dp targets end.
  static const double laneTop = rowHeight - HermesSpace.x2;

  /// The notice lane is as tall as an event: the subtle pill's 48 dp touch
  /// around its 30 dp drawing, or the island's event tile. It is part of
  /// the header ([heightFor]), so the transcript keeps it clear and nothing
  /// the lane says covers (or takes the touch of) the first row.
  static const double laneHeight = IslandMetrics.eventHeight;

  /// L14: what a chat that keeps its lane only while it is used
  /// ([FloatingHeaderLane]) covers at rest: the row alone, 40 dp less than
  /// [heightFor]. With a notice it covers [heightFor], as always.
  static double restInsetFor(BuildContext context) =>
      MediaQuery.viewPaddingOf(context).top + rowHeight;

  /// The face inside the row, left of the name: 26 dp, as v46 A's mock
  /// (tramo 5, the owner: it leaves the island the room its state word needs).
  static const double rowFaceSize = 26;

  /// The bare icon of a button in the row (tramo 10, the owner): 26 dp inside its
  /// 48 dp target, no circle.
  static const double rowIconSize = 26;

  /// Between the face and the name (v46 A).
  static const double rowFaceGap = 6;

  /// After the menu, before the face (or the name): 4 dp (tramo 8, the owner:
  /// less room taken from the island).
  static const double rowGap = HermesSpace.x1;

  /// Narrower than this, the row has no face (tramo 8, the owner): the island
  /// keeps the room its words need at their size, never shrunk under it.
  static const double faceMinRowWidth = 340;

  /// From the row's top to an event's top edge: an event fills the row but
  /// for this air above and below it.
  static const double _eventTop = (rowHeight - IslandMetrics.eventHeight) / 2;

  /// barra-1463 (the owner, T3 on his Pixel): what the header covers below its
  /// extent: the content card's rounded top corners, no fade.
  static const double scrimTail = panelRadius;

  /// T3's `ScreenContent` (Android): the content card under the header has
  /// `rounded-t-[28px]`.
  static const double panelRadius = HermesRadius.pane;

  /// T3's `ScreenContent`: the card keeps `marginHorizontal: 4` off the
  /// window's edges where the workspace is split ([splitsAround]).
  static const double splitInset = HermesSpace.x1;

  /// T3's `layout.usesSplitView` (width >= 600): Console's own "not
  /// compact" size class ([Responsive.usesRail]), the open Fold and
  /// tablets, read on the WINDOW ([chatWorkspaceWindowWidth]): a chat in a
  /// pane beside the workspace sees its pane as the screen and is still
  /// split. Read through [View], so the keyboard never rebuilds the header.
  static bool splitsAround(BuildContext context) =>
      Responsive.sizeClassForWidth(chatWorkspaceWindowWidth(context)) !=
      WindowSizeClass.compact;

  /// How far down the split card's side margins run: the window's height,
  /// past the header's own box; whatever holds the chat clips the rest.
  static double _frameDepth(BuildContext context) {
    final view = View.of(context);
    return view.physicalSize.height / view.devicePixelRatio;
  }

  /// T3's `bg-header`: the band behind the header, the theme's surface,
  /// opaque over the page; a step lighter than the page on a dark theme.
  /// The same band behind every screen's header ([HermesAppBar] too, L2).
  static Color bandColor(HermesThemeColors colors) =>
      ThemeContrast.composite(colors.surface, colors.background);

  /// The hairline, [edgeWidth] wide, along the content card's rounded top
  /// under every header (L2). Neutral: the separators' own subtle tone
  /// (`colors.divider`), never the accent. the owner (Fold, 08-dic): the
  /// accent-tinted line showed in the whole app and did not suit him.
  static Color edgeColor(HermesThemeColors colors) => colors.divider;

  /// The edge's width.
  static const double edgeWidth = 1;

  /// Like an app bar title, the island's text follows the reader's size up
  /// to this factor; past it the semantics label carries the full text.
  static const double maxTextScale = 1.34;

  /// the owner (APK 9708): with the keyboard up on the open Fold the header, the
  /// composer and its attachment left no message in between. Below this
  /// much height above the keyboard the header is [compact].
  static const double compactBelowHeight = 560;

  /// Whether a window [height] dp tall with a keyboard [keyboard] dp tall
  /// gets the [compact] header.
  static bool compactFor({required double height, required double keyboard}) =>
      keyboard > 0 && height - keyboard < compactBelowHeight;

  /// Height of the header below the top safe inset: the row and, under it,
  /// the notice lane ([laneTop] + [laneHeight]), with or without a notice
  /// and with or without the face ([compact] has none), so what the island
  /// says never moves the transcript.
  static double heightFor(TextScaler textScaler, {bool compact = false}) =>
      laneTop + laneHeight;

  /// Distance from the top of the screen to the header's bottom: what the
  /// transcript reserves above its first row and what a landing keeps
  /// clear. Reads only aspects the keyboard never changes (`viewPadding`,
  /// not `padding`, whose bottom follows the IME); the caller says when the
  /// header is [compact].
  static double insetFor(BuildContext context, {bool compact = false}) =>
      MediaQuery.viewPaddingOf(context).top +
      heightFor(MediaQuery.textScalerOf(context), compact: compact);

  /// Narrower than this between the same room on both sides, the island
  /// centres between its buttons instead: about what a name, a count and a
  /// timer take at the reader's text size.
  static const double minCentredIslandWidth = 240;

  /// The 44 dp round side buttons, on a 48 dp target. The circle under
  /// them is their face ([FloatingHeaderButton]), so the button itself is
  /// bare: it only draws its ink.
  static ButtonStyle buttonStyle(HermesThemeColors colors) =>
      IconButton.styleFrom(
        fixedSize: const Size.square(buttonSize),
        minimumSize: const Size.square(buttonSize),
        tapTargetSize: MaterialTapTargetSize.padded,
        foregroundColor: HermesChrome.of(colors).ink,
        shape: const CircleBorder(),
      );

  Widget _mascot(BuildContext context) {
    final request = mascot;
    final builder = headerMascotBuilder ?? HeaderMascotScope.maybeOf(context);
    if (request == null || builder == null || request.keepsOriginalFace) {
      return faces;
    }
    // The engine gets a fixed box: a square face, or a cluster as wide as
    // its overlapping faces, so an expanding sprite never takes the row.
    return SizedBox(
      key: const ValueKey('floating-header-mascot-box'),
      width: mascotWidthFor(request),
      height: request.size,
      child: builder(context, request),
    );
  }

  /// Width of the mascot slot for [request]: one face is square; a room
  /// cluster shows up to four faces overlapping by 40 %.
  static double mascotWidthFor(HeaderMascotRequest request) {
    final count = request.members.length.clamp(1, 4);
    return request.size + request.size * 0.6 * (count - 1);
  }

  // Its own layer, whoever hosts it. Over a Scaffold body that makes room
  // for the keyboard, the body relays out on every keyboard frame, and a
  // relayout repaints its layer: without a boundary of its own the header
  // was repainted with it (gate gint41: 55 render objects on the first
  // frame, while nothing in it rebuilt). The chat screen had given it one
  // (QA 9494); a room's header (room_screen.dart, RoomHeaderBar in a bare
  // Positioned) had not.
  // With [glass], the header is its own strip, unless the screen already
  // put it in one (a chat whose pinned chip is a piece of the same strip):
  // then its pieces join that one, and the boundary is the strip's.
  @override
  Widget build(BuildContext context) {
    final header = _TopInset(child: Builder(builder: _buildHeader));
    if (!glass) return RepaintBoundary(child: header);
    if (HermesGlassStrip.contains(context)) return header;
    // No other repaint boundary between the strip and its pieces.
    return HermesGlassStrip(priority: glassPriority, child: header);
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.hermes;
    final topPad = _TopInset.of(context);
    final height = heightFor(
      MediaQuery.textScalerOf(context),
      compact: compact,
    );
    final extent = topPad + height;
    final dark = theme.brightness == Brightness.dark;
    Widget side(Widget? button) => SizedBox.square(
      dimension: _buttonSlot,
      child: Center(child: button),
    );
    // A piece of the row: centred on the row's height.
    Widget inRow(Widget child) => SizedBox(
      height: rowHeight,
      child: Center(child: child),
    );
    final secondary = trailingSecondary;
    // What a touch on the face does: set by the island (tramo 5).
    final faceLink = IslandFaceLink();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      ),
      // The stack is as tall as the header, or as an island opened to read
      // an event in full: that one may reach further down, and it must
      // still take its touches there.
      // Clip.none: in split view the card's side margins run down the whole
      // chat, past the header's own box.
      child: Stack(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.none,
        children: [
          SizedBox(
            key: const ValueKey('floating-header'),
            width: double.infinity,
            height: extent + scrimTail,
            child: IgnorePointer(
              // barra-1463 (the owner: calcar T3, ScreenContent.tsx): the band is
              // `bg-header`, opaque down to the header's extent, and the
              // transcript below reads as T3's card: its top corners
              // rounded [panelRadius] and, split, [splitInset] off the
              // edges. No fade, no veil, no line, no shadow.
              // L2 (the owner, 04-dic): the card's edge goes up to the row, not
              // under the notice lane, and it is drawn in the theme's
              // colour. The transcript still keeps the lane clear
              // ([insetFor]): only the frame moves.
              child: CustomPaint(
                key: const ValueKey('floating-header-scrim'),
                painter: ChatHeaderBandPainter(
                  color: bandColor(colors),
                  extent: topPad + rowHeight,
                  inset: splitsAround(context) ? splitInset : 0,
                  depth: _frameDepth(context),
                  edge: edgeColor(colors),
                ),
              ),
            ),
          ),
          // barra-1463 ronda 2 (v46 A, T3's AndroidScreenHeader): one row.
          // The menu on the left, the face and the name beside it, the
          // panel and ⋯ on the right; the buttons are bare icons. Not
          // positioned: an island opened to read an event grows down from
          // its place at rest and the stack grows with it, so it still
          // takes its touches there; the buttons and the face stay put.
          if (title != null) ...[
            Positioned(
              key: const ValueKey('floating-header-row'),
              top: topPad,
              left: 0,
              right: 0,
              height: rowHeight,
              child: ChatHeaderTitleRow(
                title: title!,
                status: titleStatus,
                place: titlePlace,
                logo: titleLogo,
                after: titleTrailing,
                semanticsLabel: titleSemanticsLabel,
                placement: titlePlacement,
                // A touch on the title does what one on the island at rest
                // did (tramo 12): the island sets it. L11: else, with the
                // chat's place under the title, it opens that place.
                onTap: () {
                  final face = faceLink.onTap;
                  if (face != null) return face();
                  titlePlace?.onTap();
                },
                onLongPress: () => faceLink.onLongPress?.call(),
                leading: leading,
                trailing: [?secondary, ?trailing],
              ),
            ),
            // Ronda 150 (the owner, variante C de v71): the notice lane sits just
            // under the header row, full width up to IslandMetrics.maxWidth,
            // so the title and both capsules stay clear and reachable, and
            // the 30 dp subtle pill has room to show the detail without
            // clipping a word. Its transparent 48 dp touch area starts where
            // the capsules' 48 dp target ends ([laneTop]) and ends at the
            // header's extent ([laneHeight]): the transcript starts below it.
            Padding(
              key: const ValueKey('floating-header-lane'),
              padding: EdgeInsetsDirectional.fromSTEB(
                HermesSpace.x3,
                topPad + laneTop,
                HermesSpace.x3,
                0,
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: IslandMetrics.maxWidth,
                  ),
                  child: _laneGate(_island(context, faceLink)),
                ),
              ),
            ),
          ] else
            LayoutBuilder(
              builder: (context, constraints) {
                final faceShows =
                    !compact && constraints.maxWidth >= faceMinRowWidth;
                return Padding(
                  key: const ValueKey('floating-header-row'),
                  padding: EdgeInsets.fromLTRB(
                    _sideInset,
                    topPad,
                    _sideInset,
                    0,
                  ),
                  child: _HeaderRowScope(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Without a button on the left its slot stays: the title
                        // never takes the menu's place.
                        if (leading != null)
                          inRow(side(leading))
                        else
                          const SizedBox(width: _buttonSlot),
                        const SizedBox(width: rowGap),
                        if (faceShows) ...[
                          inRow(_rowFace(context, faceLink)),
                          const SizedBox(width: rowFaceGap),
                        ],
                        // Centred on the row at rest and with an event (whose top
                        // is the row's top plus [_eventTop]); one opened past an
                        // event's height grows down from that same top edge.
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: _eventTop),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: IslandMetrics.eventHeight,
                              ),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: _island(context, faceLink),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: _islandGap),
                        if (secondary == null)
                          inRow(side(trailing))
                        else
                          inRow(
                            Row(
                              key: const ValueKey(
                                'floating-header-trailing-pair',
                              ),
                              mainAxisSize: MainAxisSize.min,
                              children: [side(secondary), side(trailing)],
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  /// With a [lane], what the lane says is drawn (and touched) only once the
  /// chat keeps it clear: the first frame it has something to say, it is
  /// laid out and measured but not painted, and it shows in the frame the
  /// transcript makes room for it. So it never covers the first row nor
  /// takes its touch, not even for a frame.
  Widget _laneGate(Widget island) {
    final lane = this.lane;
    if (lane == null) return island;
    return ValueListenableBuilder<bool>(
      valueListenable: lane.kept,
      // Not Offstage: the island stays on stage (laid out, measured, its
      // state and animations kept); until the lane is kept it is only not
      // painted, touched or read.
      builder: (context, kept, child) => Visibility(
        key: const ValueKey('floating-header-lane-gate'),
        visible: kept,
        maintainState: true,
        maintainAnimation: true,
        maintainSize: true,
        child: child!,
      ),
      child: _LaneUse(onUsed: lane._used, child: island),
    );
  }

  /// The island: the name (and what is going on) beside the face.
  Widget _island(BuildContext context, IslandFaceLink faceLink) =>
      MediaQuery.withClampedTextScaling(
        maxScaleFactor: maxTextScale,
        child: IslandHeadroom(height: 0, face: faceLink, child: pill),
      );

  /// The face inside the row, [rowFaceSize] tall, left of the name; the
  /// voice's halo is laid around it without taking room. A touch on it does
  /// what a touch on the name does ([IslandFaceLink], tramo 5); the screen
  /// reader has the island as the one button.
  Widget _rowFace(BuildContext context, IslandFaceLink faceLink) =>
      GestureDetector(
        key: const ValueKey('floating-header-face-tap'),
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () => faceLink.onTap?.call(),
        onLongPress: () => faceLink.onLongPress?.call(),
        child: ExcludeSemantics(
          child: AnimatedOpacity(
            key: const ValueKey('floating-header-faces-visibility'),
            opacity: faceHidden ? 0 : 1,
            duration: HermesMotion.duration(context, HermesMotion.fast),
            curve: HermesMotion.standard,
            // [rowFaceSize] tall: one face is a 26 dp square; a room's
            // cluster keeps its faces at that height and takes the width
            // they need, never shrunk to fit a square.
            child: SizedBox(
              key: const ValueKey('floating-header-faces'),
              height: rowFaceSize,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: rowFaceSize),
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    if (faceHalo != null)
                      Positioned(
                        key: const ValueKey('floating-header-face-halo'),
                        left: -faceHaloSpread,
                        right: -faceHaloSpread,
                        top: -faceHaloSpread,
                        bottom: -faceHaloSpread,
                        child: faceHalo!,
                      ),
                    FittedBox(fit: BoxFit.scaleDown, child: _mascot(context)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  /// How far the voice halo reaches past the face on every side.
  static const double faceHaloSpread = 14;

  /// The 48 dp slot (touch target) of a side button.
  static const double _buttonSlot = 48;

  /// From the screen's edge to a side button's slot.
  static const double _sideInset = 8;

  /// Air between the island and the side buttons.
  static const double _islandGap = 6;

  /// Between the two right-hand buttons' targets (Vistas v3: 8 + 48 + 8 +
  /// 48 at the right edge).
  static const double pairGap = HermesSpace.x2;

  /// Width of the two right-hand buttons and the room between them.
  static const double pairWidth = 2 * _buttonSlot + pairGap;
}

/// L14 (the owner, 05-dic): the notice lane of a chat's header, kept only while
/// it says something. The header tells [kept]'s owner, through the lane,
/// when the lane has something to say; the owner keeps the lane clear
/// ([FloatingChatHeader.heightFor] instead of
/// [FloatingChatHeader.restInsetFor]) from the frame after, and the header
/// shows it in that same frame. At rest the conversation has the 40 dp.
final class FloatingHeaderLane {
  /// Whether the chat keeps the lane clear now. It follows what the lane
  /// says, one frame later, after the frame (never inside a build).
  ValueListenable<bool> get kept => _kept;
  final ValueNotifier<bool> _kept = ValueNotifier(false);

  bool _wanted = false;
  bool _scheduled = false;

  void _used(bool used) {
    if (used == _wanted) return;
    _wanted = used;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed) return;
      _kept.value = _wanted;
    });
  }

  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _kept.dispose();
  }
}

/// Tells [onUsed] whether its child takes any room, each time it is laid
/// out (an island at rest is an empty box).
class _LaneUse extends SingleChildRenderObjectWidget {
  const _LaneUse({required this.onUsed, required super.child});

  final ValueChanged<bool> onUsed;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLaneUse(onUsed);

  @override
  void updateRenderObject(BuildContext context, _RenderLaneUse renderObject) {
    renderObject.onUsed = onUsed;
  }
}

class _RenderLaneUse extends RenderProxyBox {
  _RenderLaneUse(this.onUsed);

  ValueChanged<bool> onUsed;

  @override
  void performLayout() {
    super.performLayout();
    onUsed(size.height > 0);
  }
}

/// The view as the header sees it: everything but its bottom edge.
///
/// A Scaffold that makes room for the keyboard lowers its body's
/// `viewPadding.bottom` on every keyboard frame (MediaQueryData
/// .removeViewInsets). Anything in the header that read the MediaQuery
/// then rebuilt on each frame: first the header itself (`viewPaddingOf`,
/// already fixed), then, as measured, the island's own Builder
/// from MediaQuery.withClampedTextScaling, which reads the whole data. That
/// Builder sits inside the island's LayoutBuilder, so its rebuild relaid the
/// LayoutBuilder out, and the paint climbed to the header's own boundary
/// (56 render objects in fh1215, 81 in kbp9494).
///
/// The header lives at the top: its bottom edges (padding, view padding,
/// keyboard inset) mean nothing to it. Here they are 0, so on a keyboard
/// frame the data below is equal to the last one and nothing under it is
/// notified. Only this widget rebuilds, with the same child. The top inset,
/// the text scale and the size still reach the header when they change (a
/// rotation, a cutout, the reader's text size).
/// The chat header of tramo 11 as a row of its own (barra-1463 tramo 12,
/// The owner: the same header for threads, rooms and agents' chats): a capsule
/// with [leading] (the menu or back), a capsule with [trailing] (the panel,
/// ⋯ and whatever actions the screen has), and [title] in plain text where
/// [placement] (or [FloatingChatHeader.defaultTitlePlacement]) puts it. No
/// pill, no face. [FloatingChatHeader.rowHeight] tall.
class ChatHeaderTitleRow extends StatelessWidget {
  const ChatHeaderTitleRow({
    required this.title,
    this.status,
    this.place,
    this.logo,
    this.after,
    this.semanticsLabel,
    this.onTap,
    this.onLongPress,
    this.leading,
    this.trailing = const [],
    this.placement,
    super.key,
  });

  final String title;

  /// Under the title, at its start (L2): the chat's connection in words.
  final ChatHeaderConnection? status;

  /// L11: where the chat works, under the title (replaces «En línea» when
  /// connected to a repository).
  final ChatHeaderPlace? place;

  /// Before the title, in its line (tramo 12): never cropped; the text
  /// gives way.
  final Widget? logo;

  /// After the title, in its line: never cropped; the text gives way.
  final Widget? after;

  /// What a screen reader hears for the title; null: [title].
  final String? semanticsLabel;

  /// What a touch (or a long press) on the title does: what one on the
  /// island at rest did (a room's members, an agent's «Modelo y sesión»).
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? leading;
  final List<Widget> trailing;
  final ChatHeaderTitlePlacement? placement;

  /// A capsule holding [count] buttons: their 44 dp targets and its insets;
  /// none: no capsule.
  static double capsuleWidthFor(int count) => count == 0
      ? 0
      : count * FloatingChatHeader.capsuleHeight +
            2 * FloatingChatHeader.capsuleInset;

  /// Narrower than this, the title is not drawn (a screen reader still
  /// hears it): it never steps on a capsule.
  static const double minTitleWidth = HermesSpace.x8;

  @override
  Widget build(BuildContext context) {
    const margin = FloatingChatHeader.capsuleMargin;
    const top =
        (FloatingChatHeader.rowHeight - FloatingChatHeader.capsuleHeight) / 2;
    final startWidth = capsuleWidthFor(leading == null ? 0 : 1);
    final endWidth = capsuleWidthFor(trailing.length);
    return SizedBox(
      height: FloatingChatHeader.rowHeight,
      child: _HeaderRowScope(
        capsule: true,
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            children: [
              _title(context, constraints.maxWidth, startWidth, endWidth),
              if (leading != null)
                PositionedDirectional(
                  // Keyed: the capsules keep their elements whatever the
                  // title does (an anchor in them stays mounted while its
                  // menu is open).
                  key: const ValueKey('chat-header-start-slot'),
                  start: margin,
                  top: top - _targetOverhang,
                  child: _capsule(
                    context,
                    const ValueKey('floating-header-capsule-start'),
                    [leading!],
                  ),
                ),
              if (trailing.isNotEmpty)
                PositionedDirectional(
                  key: const ValueKey('chat-header-end-slot'),
                  end: margin,
                  top: trailing.length == 1 || _reachesOut(trailing)
                      ? top - _targetOverhang
                      : top,
                  child: _capsule(
                    context,
                    const ValueKey('floating-header-capsule-end'),
                    trailing,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// One line, 15 sp semibold, ellipsed. Centred: the same free room on
  /// both sides, the wider capsule's and its margin, so it never steps on
  /// either. After the menu: from the menu's capsule to that room.
  Widget _title(
    BuildContext context,
    double width,
    double startWidth,
    double endWidth,
  ) {
    const margin = FloatingChatHeader.capsuleMargin;
    final where = placement ?? FloatingChatHeader.defaultTitlePlacement;
    final side = margin + math.max(startWidth, endWidth);
    final centred = where == ChatHeaderTitlePlacement.centered;
    final start = centred
        ? side
        : margin + startWidth + FloatingChatHeader.titleGap;
    final end = centred
        ? side
        : margin + endWidth + FloatingChatHeader.titleGap;
    if (where == ChatHeaderTitlePlacement.hidden ||
        width - start - end < minTitleWidth) {
      // Not drawn; the header still says the name to a screen reader.
      return Positioned.fill(
        key: const ValueKey('chat-header-title-slot'),
        child: Semantics(
          key: const ValueKey('chat-header-title-hidden'),
          container: true,
          header: true,
          label: title,
          child: const SizedBox.expand(),
        ),
      );
    }
    return PositionedDirectional(
      key: const ValueKey('chat-header-title-slot'),
      start: start,
      end: end,
      top: 0,
      bottom: 0,
      child: Align(
        alignment: centred
            ? Alignment.center
            : AlignmentDirectional.centerStart,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: FloatingChatHeader.maxTextScale,
          child: GestureDetector(
            key: const ValueKey('chat-header-title-tap'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            onLongPress: onLongPress,
            // Tramo 15: the touch target is 48 dp high (the text line is
            // ~21); the text stays where it was, centred in it as in the
            // row.
            child: ConstrainedBox(
              key: const ValueKey('chat-header-title-target'),
              constraints: const BoxConstraints(minHeight: HermesSpace.tap),
              child: Align(
                alignment: centred
                    ? Alignment.center
                    : AlignmentDirectional.centerStart,
                widthFactor: 1,
                heightFactor: 1,
                child: _titleAndStatus(context, centred),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The title's line and, under it at its start:
  /// - with a healthy connection (or none) and a repository ([place]):
  ///   ONLY «carpeta · rama» (L11, v73 móvil 3);
  /// - without a repository, or when the connection is not healthy (offline /
  ///   reconnecting): the connection word ([status]).
  Widget _titleAndStatus(BuildContext context, bool centred) {
    final line = _line(context, centred);
    final connection = status;
    final where = place;
    final showPlace =
        where != null &&
        (connection == null || connection == ChatHeaderConnection.online);
    if (!showPlace && connection == null) return line;
    final colors = Theme.of(context).hermes;
    final style = TextStyle(
      fontSize: statusFontSize,
      height: statusLineHeight,
      color: colors.textSecondary,
    );
    // Its own node, after the title's: a screen reader hears the title
    // first, then the place or connection.
    final Widget subtitle = showPlace
        ? _placeLine(context, where, style)
        : Semantics(
            container: true,
            child: Text(
              chatHeaderConnectionWord(Strings.of(context), connection!),
              key: const ValueKey('chat-header-status'),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          );
    return Column(
      key: const ValueKey('chat-header-title-column'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [line, subtitle],
    );
  }

  /// «console-150 · ⎇ integ3» (v73 móvil 3): the folder, and the branch
  /// after the Git tab's own glyph. One line; when room is short the folder
  /// yields before the branch so the branch stays readable (whole or
  /// ellipsed at its end).
  Widget _placeLine(
    BuildContext context,
    ChatHeaderPlace where,
    TextStyle style,
  ) {
    final branch = where.branch;
    final folderText = Text(
      where.folder,
      key: const ValueKey('chat-header-place-folder'),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    return Semantics(
      container: true,
      button: true,
      onTap: where.onTap,
      child: branch == null
          ? KeyedSubtree(
              key: const ValueKey('chat-header-place'),
              child: folderText,
            )
          : _PlaceBranchFirstRow(
              key: const ValueKey('chat-header-place'),
              textDirection: Directionality.of(context),
              minFolderWidth: statusFontSize,
              children: [
                folderText,
                ExcludeSemantics(
                  child: Text(' · ', maxLines: 1, softWrap: false, style: style),
                ),
                Padding(
                  // The glyph keeps off the branch's name.
                  padding: const EdgeInsetsDirectional.only(
                    end: HermesSpace.x1,
                  ),
                  child: Icon(
                    HIcons.call_split_rounded,
                    size: statusFontSize,
                    color: style.color,
                  ),
                ),
                Text(
                  branch,
                  key: const ValueKey('chat-header-place-branch'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ],
            ),
    );
  }

  /// The connection's words under the title: 12 sp.
  static const double statusFontSize = HermesType.sectionSize;

  /// Tight lines, so the title and its status fit the row at the header's
  /// largest text ([FloatingChatHeader.maxTextScale]).
  static const double statusLineHeight = 1.2;

  /// The title, or the logo and the title in one line, centred as one: the
  /// logo keeps its size; the title gives way (ellipsis).
  Widget _line(BuildContext context, bool centred) {
    // Its own node (L2): with the status line under it the title is still
    // the header a screen reader hears, not merged with the status.
    final text = Semantics(
      container: true,
      header: true,
      label: semanticsLabel,
      excludeSemantics: semanticsLabel != null,
      child: Text(
        title,
        key: const ValueKey('chat-header-title'),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: centred ? TextAlign.center : TextAlign.start,
        style: TextStyle(
          fontSize: FloatingChatHeader.titleFontSize,
          fontWeight: FontWeight.w600,
          color: HermesChrome.of(Theme.of(context).hermes).ink,
        ),
      ),
    );
    final mark = logo;
    final tail = after;
    if (mark == null && tail == null) return text;
    return Row(
      key: const ValueKey('chat-header-title-line'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mark != null) ...[
          ExcludeSemantics(
            child: SizedBox(
              key: const ValueKey('chat-header-title-logo'),
              height: FloatingChatHeader.titleLogoSize,
              child: FittedBox(fit: BoxFit.scaleDown, child: mark),
            ),
          ),
          const SizedBox(width: FloatingChatHeader.titleLogoGap),
        ],
        Flexible(child: text),
        if (tail != null) ...[
          const SizedBox(width: FloatingChatHeader.titleLogoGap),
          tail,
        ],
      ],
    );
  }

  /// How far a one-button capsule's 48 dp touch target reaches above and
  /// below its 44 dp drawing (tramo 16).
  static const double _targetOverhang =
      (HermesSpace.tap - FloatingChatHeader.capsuleHeight) / 2;

  /// A capsule of [buttons]: the raised surface, opaque, fully rounded, a
  /// 1 dp border; each button a bare 22 dp icon on a 44 dp target.
  ///
  /// Tramo 16 (the owner): a capsule of one button is drawn the same (44 high,
  /// 44 + 2 + 2 wide) but its button is touched on 48×48: the capsule's
  /// width and 2 dp above and below it, never on anything drawn. Two
  /// buttons side by side keep their 44: two 48s would step on each other.
  static Widget _capsule(BuildContext context, Key key, List<Widget> buttons) {
    final colors = Theme.of(context).hermes;
    final chrome = HermesChrome.of(colors);
    final decoration = ShapeDecoration(
      color: ThemeContrast.composite(chrome.raised, colors.background),
      shape: StadiumBorder(side: BorderSide(color: chrome.line)),
    );
    if (buttons.length == 1) {
      return SizedBox.square(
        dimension: HermesSpace.tap,
        child: Stack(
          alignment: Alignment.center,
          children: [
            DecoratedBox(
              key: key,
              decoration: decoration,
              child: SizedBox(
                width: capsuleWidthFor(1),
                height: FloatingChatHeader.capsuleHeight,
              ),
            ),
            _HeaderRowScope(
              capsule: true,
              target: HermesSpace.tap,
              child: buttons.single,
            ),
          ],
        ),
      );
    }
    final row = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: FloatingChatHeader.capsuleInset,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final button in buttons)
            if (button is CapsuleTallTarget)
              SizedBox(
                width: FloatingChatHeader.capsuleHeight,
                height: HermesSpace.tap,
                child: _HeaderRowScope(
                  capsule: true,
                  targetHeight: HermesSpace.tap,
                  child: Center(child: button),
                ),
              )
            else
              SizedBox.square(
                dimension: FloatingChatHeader.capsuleHeight,
                child: Center(child: button),
              ),
        ],
      ),
    );
    if (!_reachesOut(buttons)) {
      return DecoratedBox(key: key, decoration: decoration, child: row);
    }
    // Ronda 150: a [CapsuleTallTarget] is touched 2 dp above and below the
    // drawing, so the capsule's box is 48 high and the drawing, the same
    // 44, is centred in it under the buttons, as a one-button capsule's.
    return SizedBox(
      width: capsuleWidthFor(buttons.length),
      height: HermesSpace.tap,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DecoratedBox(
            key: key,
            decoration: decoration,
            child: SizedBox(
              width: capsuleWidthFor(buttons.length),
              height: FloatingChatHeader.capsuleHeight,
            ),
          ),
          row,
        ],
      ),
    );
  }

  /// Whether a capsule of several [buttons] has one touched past its
  /// drawing ([CapsuleTallTarget]).
  static bool _reachesOut(List<Widget> buttons) =>
      buttons.length > 1 &&
      buttons.any((button) => button is CapsuleTallTarget);
}

/// Ronda 150: a button of a capsule shared with another one, touched 48 dp
/// high (2 dp above and below the 44 dp drawing) on its 44 dp width, so it
/// never steps on its neighbour; drawn where its 44 dp cell put it. The
/// chat's Vistas and Ajustes (which opens «Buscar»). Elsewhere (not in a
/// capsule of several buttons) it is only its [child].
class CapsuleTallTarget extends StatelessWidget {
  const CapsuleTallTarget({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Inside a [FloatingChatHeader]'s row: its [FloatingHeaderButton]s are
/// bare icons, as T3's (v46 A).
class _HeaderRowScope extends InheritedWidget {
  const _HeaderRowScope({
    required super.child,
    this.capsule = false,
    this.target = FloatingChatHeader.capsuleHeight,
    this.targetHeight,
  });

  /// In a capsule (tramo 11): 22 dp icons on 44 dp targets.
  final bool capsule;

  /// A capsule button's touch target: 44, or 48 alone in its capsule
  /// (tramo 16); its drawing stays 44.
  final double target;

  /// Its height when it differs from [target]: 48 for a
  /// [CapsuleTallTarget] (ronda 150), whose width stays 44.
  final double? targetHeight;

  static double targetOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_HeaderRowScope>()?.target ??
      FloatingChatHeader.capsuleHeight;

  static double targetHeightOf(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<_HeaderRowScope>();
    return scope?.targetHeight ??
        scope?.target ??
        FloatingChatHeader.capsuleHeight;
  }

  static bool contains(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_HeaderRowScope>() != null;

  static bool inCapsule(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_HeaderRowScope>()?.capsule ??
      false;

  @override
  bool updateShouldNotify(_HeaderRowScope oldWidget) =>
      capsule != oldWidget.capsule ||
      target != oldWidget.target ||
      targetHeight != oldWidget.targetHeight;
}

class _TopInset extends StatelessWidget {
  const _TopInset({required this.child});

  final Widget child;

  static double of(BuildContext context) =>
      MediaQuery.viewPaddingOf(context).top;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    return MediaQuery(
      data: data.copyWith(
        padding: data.padding.copyWith(bottom: 0),
        viewPadding: data.viewPadding.copyWith(bottom: 0),
        viewInsets: data.viewInsets.copyWith(bottom: 0),
      ),
      child: child,
    );
  }
}

/// What sits behind a chat's floating header (barra-1463, T3's
/// `ScreenContent` on Android), and since L2 behind every screen's header
/// ([HermesAppBar]): the [color] band down to [extent] and, below it, the
/// frame of the content card: its two top corners rounded
/// [FloatingChatHeader.panelRadius] and, with an [inset], side margins that
/// run [depth] down from the top, past the header's own box. With an [edge]
/// the card's rounded top (not its sides) is outlined in it
/// ([FloatingChatHeader.edgeWidth]). Below [extent] nothing is painted left
/// of [start] (a side rail's column): the card starts there.
class ChatHeaderBandPainter extends CustomPainter {
  const ChatHeaderBandPainter({
    required this.color,
    required this.extent,
    required this.inset,
    required this.depth,
    this.edge,
    this.start = 0,
  });

  final Color color;
  final double extent;
  final double inset;
  final double depth;
  final Color? edge;
  final double start;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = Radius.circular(FloatingChatHeader.panelRadius);
    final corners = extent + FloatingChatHeader.panelRadius;
    final bottom = inset > 0 ? math.max(depth, corners) : corners;
    final frame = Path()
      ..addRect(Rect.fromLTRB(0, 0, size.width, extent))
      ..addRect(Rect.fromLTRB(start, extent, size.width, bottom));
    final card = Path()
      ..addRRect(
        RRect.fromLTRBAndCorners(
          start + inset,
          extent,
          size.width - inset,
          bottom + FloatingChatHeader.panelRadius,
          topLeft: radius,
          topRight: radius,
        ),
      );
    canvas.drawPath(
      Path.combine(PathOperation.difference, frame, card),
      Paint()..color = color,
    );
    final line = edge;
    if (line == null) return;
    // The card's rounded top only: split, its sides run the whole chat and
    // stay plain.
    canvas
      ..save()
      ..clipRect(Rect.fromLTRB(start, 0, size.width, corners))
      ..drawPath(
        card,
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = FloatingChatHeader.edgeWidth,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(ChatHeaderBandPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.extent != extent ||
      oldDelegate.inset != inset ||
      oldDelegate.depth != depth ||
      oldDelegate.edge != edge ||
      oldDelegate.start != start;
}

/// A 44 dp round side button of the floating header (48 dp target): its
/// face is the circle in the tone of everything that floats, or, in a
/// frosting header ([HermesGlassStrip]), the composer's veil over the
/// strip's blur, with no shadow.
///
/// [toggled] makes it a switch that shows its state (Vistas v3: the
/// workspace is open): a soft accent fill and [selectedIcon]. With
/// [onLongPress] a small chevron in the circle says there is more, and a
/// screen reader gets it as the action [longPressLabel].
class FloatingHeaderButton extends StatelessWidget {
  const FloatingHeaderButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.mirrored = false,
    this.selectedIcon,
    this.toggled,
    this.highlighted = false,
    this.onLongPress,
    this.longPressLabel,
    this.showLongPressIndicator = true,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// Draws [icon] flipped left to right (a side panel on the left).
  final bool mirrored;

  /// The icon while [toggled] is on.
  final IconData? selectedIcon;

  /// Null: a plain button. Otherwise a switch, on or off.
  final bool? toggled;

  /// Shown as on (the soft accent face, [selectedIcon]) without being a
  /// switch: a button that opens a menu and says something is on (the owner's
  /// final «Vistas»: a panel beside the chat).
  final bool highlighted;
  final VoidCallback? onLongPress;
  final String? longPressLabel;

  /// Shows the chevron when a long press is available.
  final bool showLongPressIndicator;

  /// The accent laid over the face of a button that is on.
  static const double _onTint = 0.16;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final chrome = HermesChrome.of(colors);
    final on = (toggled ?? false) || highlighted;
    // The glyph's colour is set here, so IconButton cannot dim it: a
    // button that cannot be used takes the muted ink (REVIEW-Q9-VISTAS3 P3).
    final glyph = Icon(
      on ? selectedIcon ?? icon : icon,
      // In a chat header's row: 26 dp, bare (tramo 10).
      size: _HeaderRowScope.inCapsule(context)
          ? FloatingChatHeader.capsuleIconSize
          : _HeaderRowScope.contains(context)
          ? FloatingChatHeader.rowIconSize
          : HermesIcon.lg,
      color: onPressed == null
          ? chrome.mutedInk
          : on
          ? colors.accentText
          : chrome.ink,
    );
    final base = HermesGlassStrip.of(context)?.veil ?? chrome.fill;
    final face = DecoratedBox(
      key: const ValueKey('floating-header-button-face'),
      decoration: ShapeDecoration(
        color: on
            ? Color.alphaBlend(colors.accent.withValues(alpha: _onTint), base)
            : base,
        shape: CircleBorder(
          side: BorderSide(
            color: on ? colors.accent.withValues(alpha: 0.5) : chrome.line,
          ),
        ),
      ),
      child: const SizedBox.square(dimension: FloatingChatHeader.buttonSize),
    );
    final more = onLongPress;
    Widget button = IconButton(
      // A tooltip answers a long press too: with one of its own, the
      // button's name goes to the screen reader below instead.
      tooltip: more == null ? tooltip : null,
      onPressed: onPressed,
      icon: mirrored ? Transform.flip(flipX: true, child: glyph) : glyph,
      style: FloatingChatHeader.buttonStyle(colors),
    );
    if (more != null) {
      button = GestureDetector(onLongPress: more, child: button);
    }
    if (toggled != null || more != null) {
      button = MergeSemantics(
        child: Semantics(
          label: more == null ? null : tooltip,
          toggled: toggled,
          onLongPress: more,
          customSemanticsActions: more == null || longPressLabel == null
              ? null
              : {CustomSemanticsAction(label: longPressLabel!): more},
          child: button,
        ),
      );
    }
    // Tramo 16: a 48 dp target around a 44 dp drawing keeps the chevron
    // where the 44 dp cell had it; ronda 150: a target taller than wide
    // only reaches out above and below.
    final inCapsule = _HeaderRowScope.inCapsule(context);
    final targetWidth = inCapsule
        ? _HeaderRowScope.targetOf(context)
        : HermesSpace.tap;
    final targetHeight = inCapsule
        ? _HeaderRowScope.targetHeightOf(context)
        : HermesSpace.tap;
    final overhangX = inCapsule
        ? (targetWidth - FloatingChatHeader.capsuleHeight) / 2
        : 0.0;
    final overhangY = inCapsule
        ? (targetHeight - FloatingChatHeader.capsuleHeight) / 2
        : 0.0;
    final indicator = more != null && showLongPressIndicator
        ? PositionedDirectional(
            end: HermesSpace.x2 + overhangX,
            bottom: HermesSpace.x2 + overhangY,
            child: IgnorePointer(
              child: Icon(
                HIcons.expand_more_rounded,
                key: const ValueKey('floating-header-button-more'),
                size: HermesSpace.x3,
                color: on ? colors.accentText : chrome.mutedInk,
              ),
            ),
          )
        : null;
    // v46 A (T3's header): in a chat header's row the button is a bare
    // icon, no circle, no gel.
    if (_HeaderRowScope.contains(context)) {
      return SizedBox(
        width: targetWidth,
        height: targetHeight,
        child: Stack(
          alignment: Alignment.center,
          children: [button, ?indicator],
        ),
      );
    }
    // The gel of every round button (rims, sheen, a press that compresses
    // it) over the face: the same material as the list's buttons.
    return SizedBox.square(
      dimension: HermesSpace.tap,
      child: HermesGelSurface(
        key: const ValueKey('floating-header-button-gel'),
        inset: (HermesSpace.tap - FloatingChatHeader.buttonSize) / 2,
        child: Stack(
          alignment: Alignment.center,
          children: [
            HermesGlassPiece(shape: const CircleBorder(), child: face),
            button,
            if (more != null && showLongPressIndicator)
              PositionedDirectional(
                end: HermesSpace.x2,
                bottom: HermesSpace.x2,
                child: IgnorePointer(
                  child: Icon(
                    HIcons.expand_more_rounded,
                    key: const ValueKey('floating-header-button-more'),
                    size: HermesSpace.x3,
                    color: on ? colors.accentText : chrome.mutedInk,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// L11: lays out `[folder, separator, icon, branch]` on one line while giving
/// the branch priority over the folder. The branch keeps its full width if it
/// fits; whatever remains goes to the folder (which ellipsizes first). If the
/// branch alone fills the line (or leaves less than [minFolderWidth] for a
/// truncated folder), the folder and separator collapse to zero so there is
/// no stray separator and the branch ellipsizes at its end.
class _PlaceBranchFirstRow extends MultiChildRenderObjectWidget {
  const _PlaceBranchFirstRow({
    required this.textDirection,
    required this.minFolderWidth,
    required super.children,
    super.key,
  });

  final TextDirection textDirection;
  final double minFolderWidth;

  @override
  _RenderPlaceBranchFirst createRenderObject(BuildContext context) =>
      _RenderPlaceBranchFirst(textDirection, minFolderWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPlaceBranchFirst renderObject,
  ) {
    renderObject
      ..textDirection = textDirection
      ..minFolderWidth = minFolderWidth;
  }
}

class _PlaceParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderPlaceBranchFirst extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PlaceParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PlaceParentData> {
  _RenderPlaceBranchFirst(this._textDirection, this._minFolderWidth);

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  double _minFolderWidth;
  set minFolderWidth(double value) {
    if (_minFolderWidth == value) return;
    _minFolderWidth = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PlaceParentData) {
      child.parentData = _PlaceParentData();
    }
  }

  @override
  void performLayout() {
    final folder = firstChild;
    final sep = folder == null ? null : childAfter(folder);
    final icon = sep == null ? null : childAfter(sep);
    final branch = icon == null ? null : childAfter(icon);
    if (folder == null || sep == null || icon == null || branch == null) {
      size = constraints.smallest;
      return;
    }

    final maxW = constraints.maxWidth;
    final maxH = constraints.maxHeight;
    BoxConstraints loose(double w) =>
        BoxConstraints(maxWidth: w, maxHeight: maxH);

    // 1. Branch and its glyph first: the branch keeps every pixel it needs.
    icon.layout(loose(maxW), parentUsesSize: true);
    final branchBudget = maxW.isFinite
        ? math.max(0.0, maxW - icon.size.width)
        : double.infinity;
    branch.layout(loose(branchBudget), parentUsesSize: true);

    // 2. Folder and separator take whatever room is left.
    final leftAfterBranch = maxW.isFinite
        ? math.max(0.0, maxW - icon.size.width - branch.size.width)
        : double.infinity;
    sep.layout(loose(leftAfterBranch), parentUsesSize: true);
    final folderBudget = leftAfterBranch.isFinite
        ? math.max(0.0, leftAfterBranch - sep.size.width)
        : double.infinity;

    var showFolder = folderBudget > 0;
    if (showFolder && folderBudget < _minFolderWidth) {
      final natural = folder.getDryLayout(loose(double.infinity)).width;
      if (natural > folderBudget) {
        showFolder = false;
      }
    }
    if (showFolder) {
      folder.layout(loose(folderBudget), parentUsesSize: true);
      if (folder.size.width <= 0) showFolder = false;
    }
    if (!showFolder) {
      folder.layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
      sep.layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
    }

    final totalW =
        folder.size.width +
        sep.size.width +
        icon.size.width +
        branch.size.width;
    final totalH = math.max(
      math.max(folder.size.height, sep.size.height),
      math.max(icon.size.height, branch.size.height),
    );
    size = constraints.constrain(Size(totalW, totalH));

    final ordered = _textDirection == TextDirection.rtl
        ? [branch, icon, sep, folder]
        : [folder, sep, icon, branch];
    var x = 0.0;
    for (final child in ordered) {
      final dy = (size.height - child.size.height) / 2;
      (child.parentData! as _PlaceParentData).offset = Offset(x, dy);
      x += child.size.width;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    while (child != null) {
      final data = child.parentData! as _PlaceParentData;
      if (child.size.width > 0 && child.size.height > 0) {
        context.paintChild(child, offset + data.offset);
      }
      child = data.nextSibling;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  double computeMinIntrinsicWidth(double height) {
    final folder = firstChild;
    final sep = folder == null ? null : childAfter(folder);
    final icon = sep == null ? null : childAfter(sep);
    final branch = icon == null ? null : childAfter(icon);
    if (icon == null || branch == null) return 0;
    return icon.getMinIntrinsicWidth(height) +
        branch.getMinIntrinsicWidth(height);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    var total = 0.0;
    var child = firstChild;
    while (child != null) {
      total += child.getMaxIntrinsicWidth(height);
      child = childAfter(child);
    }
    return total;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    var maxH = 0.0;
    var child = firstChild;
    while (child != null) {
      maxH = math.max(maxH, child.getMinIntrinsicHeight(width));
      child = childAfter(child);
    }
    return maxH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    var maxH = 0.0;
    var child = firstChild;
    while (child != null) {
      maxH = math.max(maxH, child.getMaxIntrinsicHeight(width));
      child = childAfter(child);
    }
    return maxH;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);
}
