import 'package:flutter/material.dart';

import '../companion/models/companion.dart';
import '../companion/models/companion_animation_state.dart';
import '../companion/render/spritesheet_renderer.dart';

/// A profile's pet identity: a still idle frame, with no presence or app size
/// preference. The floating app mascot retains its own animation renderer.
///
/// The chat header's face ([animate]) moves, as the official Hermes app's
/// pets: it breathes in [state] idle and runs while the agent works, with
/// [SpritesheetRenderer]'s own cost policy (no frames with reduced motion,
/// off a visible route or in the background).
class ProfilePetAvatar extends StatelessWidget {
  const ProfilePetAvatar({
    super.key,
    required this.pet,
    required this.size,
    this.animate = false,
    this.state = CompanionAnimationState.idle,
  });
  final Companion pet;
  final double size;
  final bool animate;
  final CompanionAnimationState state;

  @override
  Widget build(BuildContext context) => SpritesheetRenderer(
    key: ValueKey('profile-pet-${pet.slug}'),
    companion: pet,
    state: state,
    size: size,
    animate: animate,
  );
}
