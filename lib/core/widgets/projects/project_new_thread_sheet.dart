// "New thread in <project>": pick the bot, then the caller starts the chat in
// the folder with that bot. Desktop does the same through
// `goToProject(id, {newSession})` (`store/projects.ts`); ccode creates the
// thread with `cwd` + `cwd_explicit` + `idempotency_key`
// (`src/hermes/client.ts::createThread`), which is what `ProjectChatRequest
// .newChat` ends up sending.
import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../hermes_premium_ui.dart' show showHermesFloatingSurface;
import '../profile_face.dart';
import 'projects_all_bots.dart';
import '../../design/tokens.dart' show HermesSpace;

/// Returns the chosen bot's name, or null when dismissed. [preselected] (the
/// active bot) is listed first.
Future<String?> showProjectNewThreadSheet(
  BuildContext context, {
  required String folderLabel,
  required List<ProjectBot> bots,
  String? preselected,
}) => showHermesFloatingSurface<String>(
  context: context,
  surfaceKey: const ValueKey('proj-new-thread-sheet'),
  builder: (sheet) => ProjectNewThreadSheet(
    folderLabel: folderLabel,
    bots: bots,
    preselected: preselected,
    onPick: (name) => Navigator.of(sheet).pop(name),
  ),
);

class ProjectNewThreadSheet extends StatelessWidget {
  final String folderLabel;
  final List<ProjectBot> bots;
  final String? preselected;
  final ValueChanged<String> onPick;

  const ProjectNewThreadSheet({
    required this.folderLabel,
    required this.bots,
    required this.onPick,
    this.preselected,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final ordered = [
      ...bots.where((bot) => bot.name == preselected),
      ...bots.where((bot) => bot.name != preselected),
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x2,
        HermesSpace.x5,
        HermesSpace.x2,
        HermesSpace.x3,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x3),
            child: Text(
              strings.projNewThreadIn(folderLabel),
              key: const ValueKey('proj-new-thread-title'),
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x3,
              2,
              HermesSpace.x3,
              HermesSpace.x2,
            ),
            child: Text(
              strings.projNewThreadPickBot,
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
          ),
          for (final bot in ordered)
            ListTile(
              key: ValueKey('proj-new-thread-bot-${bot.name}'),
              leading: ProfileFace(profileName: bot.name, size: 36),
              title: Text(
                strings.projStartThreadHere(bot.label),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => onPick(bot.name),
            ),
        ],
      ),
    );
  }
}
