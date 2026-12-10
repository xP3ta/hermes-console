import 'package:flutter/widgets.dart';

import '../../companion/models/companion_animation_state.dart';

import '../floating_chat_header.dart';
import 'mascot_identity.dart';
import 'mascot_sprite.dart';
import 'mascot_state.dart';

/// The floating header's mascot (#187 seam) drawn by the sprite engine
/// (#189). Mounted once above the navigator through [HeaderMascotScope].
///
/// QA 9493: the header asks the engine only when it has NO original face to
/// show (`HeaderMascotRequest.keepsOriginalFace` is false): the default
/// Hermes chat without a companion. Bots, rooms and profiles keep their own
/// faces, so the engine only ever draws Hermes' own sprite and never picks a
/// sprite for somebody else.
///
/// barra-1463 ronda 2 (the owner: «como la app oficial de Hermes»): the sprite
/// breathes while idle and moves about while the agent works, with
/// [MascotSprite]'s own states and cost policy: zero frames and timers with
/// reduced motion, on a covered route, behind the App Lock or in the
/// background. This supersedes QA 9493's «always still».
Widget buildHeaderMascot(BuildContext context, HeaderMascotRequest request) {
  return MascotSprite(
    key: const ValueKey('header-mascot'),
    state: mascotStateOfHeader(request.state),
    identity: MascotIdentity.hermes,
    size: request.size,
    name: request.name ?? request.identity,
    header: true,
    still: request.still,
  );
}

/// L2: Hermes' sprite drawn still OUTSIDE the header (the empty chat's
/// profile chip). It never claims the header ([MascotSprite.header]), so it
/// is not counted as the chat's header mascot and the floating mascot keeps
/// its place.
Widget buildStillMascot(HeaderMascotRequest request) => MascotSprite(
  state: mascotStateOfHeader(request.state),
  identity: MascotIdentity.hermes,
  size: request.size,
  name: request.name ?? request.identity,
  still: true,
);

/// The header's state from what the chat is doing: waiting when the turn
/// asks the user something, working while a turn is live, idle otherwise.
/// Offline stays with the island's dot.
HeaderMascotState headerMascotStateOf({
  required bool turnActive,
  required bool waitingForUser,
}) => waitingForUser
    ? HeaderMascotState.waiting
    : turnActive
    ? HeaderMascotState.working
    : HeaderMascotState.idle;

/// The pet's animation for the header's state (the profile's companion,
/// [SpritesheetRenderer]): it runs while the agent works, waits while the
/// turn waits for the user, and idles (breathing) otherwise.
CompanionAnimationState companionStateOfHeader(HeaderMascotState state) =>
    switch (state) {
      HeaderMascotState.thinking ||
      HeaderMascotState.working ||
      HeaderMascotState.speaking => CompanionAnimationState.run,
      HeaderMascotState.waiting => CompanionAnimationState.waiting,
      HeaderMascotState.idle ||
      HeaderMascotState.offline => CompanionAnimationState.idle,
    };

/// The header's coarse state as a mascot state, for surfaces that do let
/// their mascot move.
MascotState mascotStateOfHeader(HeaderMascotState state) => switch (state) {
  HeaderMascotState.idle => MascotState.idle,
  HeaderMascotState.thinking => MascotState.thinking,
  HeaderMascotState.speaking => MascotState.thinking,
  HeaderMascotState.working => MascotState.tool,
  HeaderMascotState.waiting => MascotState.needsYou,
  HeaderMascotState.offline => MascotState.offline,
};
