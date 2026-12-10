// A thread of a project listed with the bot that owns it. In the all-bots
// scope a folder mixes the threads of several bots, so each row names its bot
// next to the face (`ProfileFace`, the same face the chat list uses).
import 'package:flutter/material.dart';

import '../../models/desktop_control_center.dart';
import 'project_folder_widgets.dart';

class ProjectThreadRow extends StatelessWidget {
  final ProjectSessionPreview session;

  /// The owner's display name; null outside the all-bots scope (the row is
  /// then a plain [ProjectChatRow]).
  final String? ownerName;
  final String? context;
  final VoidCallback onTap;

  const ProjectThreadRow({
    required this.session,
    required this.onTap,
    this.ownerName,
    this.context,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final owner = ownerName?.trim() ?? '';
    final second = [if (owner.isNotEmpty) owner, ?this.context].join(' · ');
    return ProjectChatRow(
      session: session,
      onTap: onTap,
      context: second.isEmpty ? null : second,
    );
  }
}
