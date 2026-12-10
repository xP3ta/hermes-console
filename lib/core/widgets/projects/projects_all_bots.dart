// Scope of the projects centre: every bot's projects at once, or the active
// bot's. Hermes Desktop keeps the same switch (`$profileScope` /
// `ALL_PROFILES`, `apps/desktop/src/store/projects.ts::viewingAllProfiles`,
// only when more than one profile exists) and reads the all-bots tree with one
// REST call (`refreshProjectTreeAcrossProfiles`). Writes never follow the
// scope: they stay with the live profile (`writableProjectProfile`).
import 'dart:async';

import '../../models/agent_profile.dart';
import '../../models/project_tree_all.dart';
import '../../services/bot_mention_roster.dart';
import '../../services/connection_manager.dart';
import '../../services/desktop_control_gateway.dart';
import '../../services/projects_all_profiles.dart';
import '../../services/tui_gateway_client.dart' show HermesDesktopGateway;

enum ProjectsScope { allBots, activeBot }

/// A bot the projects centre can show or start a thread with.
final class ProjectBot {
  final String name;
  final String label;

  const ProjectBot(this.name, [String? label])
    : label = label == null || label == '' ? name : label;

  factory ProjectBot.fromProfile(AgentProfile profile) {
    final display = profile.displayName.trim();
    return ProjectBot(profile.name.trim(), display.isEmpty ? null : display);
  }
}

/// Desktop's expanded preview window (`projectTreePreviewLimit` with "show
/// all sessions"): used when a project is entered, so its lanes list every
/// thread and not the three of the overview.
const int kProjectEnteredPreviewLimit = 2000;

/// What the projects centre needs to show every bot at once.
final class ProjectsAllBotsSource {
  const ProjectsAllBotsSource({
    required this.read,
    required this.bots,
    this.changes,
  });

  /// The all-bots tree. Throws [ProjectsAllProfilesUnsupported] when this
  /// Hermes has no such route.
  final Future<AllProfilesProjectTree> Function({int previewLimit}) read;

  /// The bots of this Hermes (the same roster the mention picker uses).
  final Future<List<ProjectBot>> Function() bots;

  /// One event per `projects.changed`; null when nothing pushes it.
  final Stream<void> Function()? changes;

  /// The real source: Dashboard REST for the tree, the gateway roster for the
  /// bots, `projects.changed` from the gateway's event stream.
  factory ProjectsAllBotsSource.live(
    SavedConnection connection,
    HermesDesktopControlGateway gateway,
  ) {
    final dashboard = DashboardClient.lazy(connection);
    Future<List<ProjectBot>> bots() async {
      final profiles = gateway is BotMentionRosterGateway
          ? await (gateway as BotMentionRosterGateway).loadMentionProfiles()
          : await dashboard.getProfiles();
      return [
        for (final profile in profiles)
          if (profile.name.trim().isNotEmpty) ProjectBot.fromProfile(profile),
      ];
    }

    final reader = ProjectsAllProfilesReader(
      get: (endpoint) =>
          dashboard.apiGetWithin(endpoint, timeout: const Duration(seconds: 60)),
      profileNames: () async => [for (final bot in await bots()) bot.name],
    );
    return ProjectsAllBotsSource(
      read: ({int previewLimit = 3}) => reader.read(previewLimit: previewLimit),
      bots: bots,
      changes: gateway is HermesDesktopGateway
          ? () => _gatewayChanges(gateway as HermesDesktopGateway)
          : null,
    );
  }
}

/// `projects.changed` needs the gateway socket: the all-bots tree itself is a
/// REST read, so nothing else would have opened it.
Stream<void> _gatewayChanges(HermesDesktopGateway gateway) async* {
  try {
    await gateway.connect();
  } catch (_) {
    // Offline or refused: the manual refresh still works.
  }
  yield* projectsChanges(gateway.events);
}
