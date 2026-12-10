import '../services/screen_read_timing.dart';
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/ui/agents_settings_screen.dart';
import '../services/connection_manager.dart';
import '../services/ssh_profile_presence.dart';
import '../settings/settings_deep_link.dart';
import '../settings/settings_sections.dart';
import '../utils/responsive.dart';
import '../theme/app_theme.dart';
import 'about_screen.dart';
import 'activity_screen.dart';
import 'gateway_manager_screen.dart';
import 'guided_tours_screen.dart';
import 'models_screen.dart';
import 'nous_account_screen.dart';
import 'notification_settings_screen.dart';
import 'profiles_screen.dart';
import 'settings_screen.dart';
import 'ssh_screen.dart';
import 'look_feel_screen.dart';
import 'tools_hub_screen.dart';

/// Ajustes de la app (1.4.0): what belongs to the app and the server, in the
/// groups of the approved layout. What belongs to one bot (model, skills,
/// memory, keys…) is in that bot's profile (`ProfileHubScreen`), not here.
///
/// It is the landing page of the dock's gear. Every row opens ITS screen with
/// only its own settings, and no two rows open the same screen: Seguridad,
/// Chat, Datos and Mantenimiento are [SettingsSectionScreen]s (the same cards
/// the full list shows for that section, built once); Aspecto is its one
/// screen ([LookFeelScreen]) with every control of the look once (L7).
/// [SettingsScreen] stays as the engine behind them (its rows, the deep
/// links) but has no row of its own here: every setting is on the screen of
/// its part, two taps from this page at most.
///
/// A request for a part of Settings ([SettingsDeepLink.request]) while this
/// screen is the one in front opens that part's screen. In a wide window
/// (the Fold unfolded, a tablet) the list sits beside a detail pane and the
/// rows that are sections show their screen there.
///
/// [connection] may be null (no instance yet): the rows that need a server
/// say so and the rest (Instancias) work.
class AppSettingsScreen extends StatefulWidget {
  const AppSettingsScreen({
    required this.connManager,
    this.connection,
    super.key,
  });

  final SavedConnection? connection;
  final ConnectionManager connManager;

  @override
  State<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends State<AppSettingsScreen> {
  /// The section shown in the detail pane of a wide window.
  SettingsSection _selected = SettingsSection.security;

  @override
  void initState() {
    super.initState();
    // `[lecturas]`: every way in (menu, Home cards, dock, notifications,
    // a restored tab) starts this screen's load; the menu's mark is reused.
    ScreenReadTiming.opened('settings', owner: this);
    SettingsDeepLink.pending.addListener(_onDeepLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onDeepLink());
  }

  @override
  void dispose() {
    SettingsDeepLink.pending.removeListener(_onDeepLink);
    super.dispose();
  }

  /// A part of Settings was asked for: show ITS screen (in the pane of a wide
  /// window), not the whole list. Only the screen in front answers; under
  /// the full list (when it is open) the request is that list's to scroll.
  void _onDeepLink() {
    final section = SettingsDeepLink.pending.value;
    final conn = widget.connection;
    if (!mounted ||
        section == null ||
        conn == null ||
        !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    SettingsDeepLink.pending.value = null;
    if (Responsive.isExpanded(context) &&
        appSettingsPaneSections.contains(section)) {
      setState(() => _selected = section);
      return;
    }
    unawaited(
      openSettingsSection(
        context,
        section: section,
        connection: conn,
        connManager: widget.connManager,
      ),
    );
  }

  Future<void> _open(
    BuildContext context,
    HermesToolDestination destination,
  ) async {
    final section = appSettingsRowSections[destination.id];
    if (section != null &&
        destination.enabled &&
        appSettingsPaneSections.contains(section)) {
      setState(() => _selected = section);
      return;
    }
    await openHermesToolDestination(context, destination);
  }

  Widget _layout(BuildContext context, Widget list) {
    final conn = widget.connection!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          key: const ValueKey('app-settings-list'),
          width: Responsive.settingsCategoryPaneWidth,
          child: list,
        ),
        VerticalDivider(
          width: 1,
          thickness: 1,
          color: Theme.of(context).hermes.divider,
        ),
        Expanded(
          child: KeyedSubtree(
            key: ValueKey('app-settings-detail-${_selected.name}'),
            child: ColoredBox(
              color: Theme.of(context).hermes.background,
              child: Material(
                type: MaterialType.transparency,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: Responsive.maxContentWidth,
                    ),
                    child: settingsSectionScreen(
                      section: _selected,
                      connection: conn,
                      connManager: widget.connManager,
                      embedded: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final conn = widget.connection;
    final wide = conn != null && Responsive.isExpanded(context);
    // The SSH row says how to start while there is no SSH profile.
    return ValueListenableBuilder<bool>(
      valueListenable: SshProfilePresence.instance,
      builder: (context, hasSsh, _) => ToolsHubScreen(
        title: strings.setTitle,
        searchHint: strings.navSettingsSearch,
        destinations: buildAppSettingsDestinations(
          context: context,
          connection: conn,
          connManager: widget.connManager,
          capabilities: conn == null
              ? const CapabilityMatrix()
              : widget.connManager.loadCapabilities(conn.id),
          hasSshProfile: hasSsh,
        ),
        connection: conn,
        connManager: widget.connManager,
        opener: wide ? _open : null,
        bodyLayout: wide ? _layout : null,
      ),
    );
  }
}

/// The rows of [AppSettingsScreen] that are a section of Settings, and which.
const Map<String, SettingsSection> appSettingsRowSections = {
  'security': SettingsSection.security,
  'data': SettingsSection.data,
  'chat': SettingsSection.chat,
  'maintenance': SettingsSection.system,
};

/// The sections the detail pane of a wide window can hold (the ones that are
/// cards of preferences; the others are pages with a screen of their own).
final Set<SettingsSection> appSettingsPaneSections = {
  ...appSettingsRowSections.values,
};

/// The rows of [AppSettingsScreen], in order. One list is the table the tests
/// walk: every row must open its screen from here.
List<HermesToolDestination> buildAppSettingsDestinations({
  required BuildContext context,
  required SavedConnection? connection,
  required ConnectionManager connManager,
  required CapabilityMatrix capabilities,
  bool hasSshProfile = false,
}) {
  final strings = Strings.of(context);
  final conn = connection;

  bool enabled([CapState? capability]) =>
      conn != null && (capability == null || !capability.isNo);

  String? disabledReason([CapState? capability]) {
    if (conn == null) return strings.drawerNeedInstance;
    if (capability?.isNo ?? false) return strings.drawerUnsupported;
    return null;
  }

  /// A row that opens the screen of [section] with only its own cards. Its
  /// label is that screen's title, so the row and the page it opens say the
  /// same thing.
  HermesToolDestination settingsSection({
    required String id,
    required String group,
    required IconData icon,
    required SettingsSection section,
    String? subtitle,
    List<String> searchTerms = const [],
  }) => HermesToolDestination(
    id: id,
    group: group,
    icon: icon,
    label: settingsSectionScreenTitle(strings, section),
    subtitle: subtitle,
    searchTerms: searchTerms,
    enabled: enabled(),
    disabledReason: disabledReason(),
    builder: (_) => settingsSectionScreen(
      section: section,
      connection: conn!,
      connManager: connManager,
    ),
  );

  final groupConnection = strings.navGroupConnection;
  final groupSecurity = strings.navGroupSecurityData;
  final groupLook = strings.navGroupLook;
  final groupChatVoice = strings.navGroupChatVoice;
  final groupAlerts = strings.navGroupAlerts;
  final groupServer = strings.navGroupServer;
  final groupHelp = strings.navGroupHelp;

  return [
    HermesToolDestination(
      id: 'instances',
      group: groupConnection,
      icon: HIcons.router_outlined,
      label: strings.drawerInstances,
      builder: (_) => GatewayManagerScreen(connManager: connManager),
    ),
    HermesToolDestination(
      id: 'ssh',
      group: groupConnection,
      icon: HIcons.terminal_outlined,
      label: strings.drawerSsh,
      subtitle: hasSshProfile ? null : strings.navSshStartHint,
      enabled: enabled(),
      disabledReason: disabledReason(),
      builder: (_) => SshScreen(connection: conn!),
    ),
    settingsSection(
      id: 'security',
      group: groupSecurity,
      icon: HIcons.shield_outlined,
      section: SettingsSection.security,
    ),
    // Caché is a row of Datos (`settings-cache`), not a row of its own here:
    // without the cache store this row opened Datos itself, twice the same
    // screen (L7).
    settingsSection(
      id: 'data',
      group: groupSecurity,
      icon: HIcons.settings_backup_restore_rounded,
      section: SettingsSection.data,
      searchTerms: [strings.cacheTitle],
    ),
    // One row, one screen: themes, font, wallpaper, dock, pets and
    // characters, haptics… each control once (L7). Before there were four
    // rows here (Look & Feel, Mascotas y personajes, Chat and «Aspecto, dock
    // e idioma») and two of them held the same controls.
    HermesToolDestination(
      id: 'appearance',
      group: groupLook,
      icon: HIcons.palette_outlined,
      label: strings.lflTitle,
      subtitle: strings.lflEntrySubtitle,
      // What had rows of its own and lives in Aspecto now.
      searchTerms: [
        strings.themesTitle,
        strings.lflFont,
        strings.cwpTitle,
        strings.dockSettingsTitle,
        strings.petScreenTitle,
        strings.charactersTitle,
        strings.lflHapticsTitle,
        strings.setLanguage,
        strings.setHeaderTitle,
      ],
      enabled: enabled(),
      disabledReason: disabledReason(),
      builder: (_) => settingsSectionScreen(
        section: SettingsSection.appearance,
        connection: conn!,
        connManager: connManager,
      ),
    ),
    // How a chat behaves and how it is spoken and heard: neither the look
    // of the app nor its alerts, where they were.
    settingsSection(
      id: 'chat',
      group: groupChatVoice,
      icon: HIcons.chat_bubble_outline_rounded,
      section: SettingsSection.chat,
      // Rows of Chat a search should reach by their own name (PR #243, #244).
      searchTerms: [strings.linkOpenOutsideTitle, strings.slSwipeArchiveTitle],
    ),
    HermesToolDestination(
      id: 'voice-app',
      group: groupChatVoice,
      icon: HIcons.record_voice_over_outlined,
      label: settingsSectionScreenTitle(strings, SettingsSection.voice),
      subtitle: strings.setVoice,
      enabled: enabled(),
      disabledReason: disabledReason(),
      builder: (_) => settingsSectionScreen(
        section: SettingsSection.voice,
        connection: conn!,
        connManager: connManager,
      ),
    ),
    HermesToolDestination(
      id: 'notifications',
      group: groupAlerts,
      icon: HIcons.notifications_outlined,
      label: strings.notifTitle,
      subtitle: strings.navAlertsSub,
      builder: (_) => const NotificationSettingsScreen(),
    ),
    HermesToolDestination(
      id: 'models',
      group: groupServer,
      icon: HIcons.memory_outlined,
      label: strings.navModelsProviders,
      enabled: enabled(capabilities.modelsRead),
      disabledReason: disabledReason(capabilities.modelsRead),
      builder: (_) => ModelsScreen(connection: conn!),
    ),
    HermesToolDestination(
      id: 'nous-account',
      group: groupServer,
      icon: HIcons.account_circle_outlined,
      label: strings.nacScreenTitle,
      subtitle: strings.nacSettingsSubtitle,
      enabled: enabled(capabilities.modelsRead),
      disabledReason: disabledReason(capabilities.modelsRead),
      builder: (_) => NousAccountScreen(connection: conn!),
    ),
    HermesToolDestination(
      id: 'profiles',
      group: groupServer,
      icon: HIcons.account_tree_outlined,
      label: strings.pfuManageProfiles,
      subtitle: strings.pfuManageProfilesSub,
      enabled: enabled(),
      disabledReason: disabledReason(),
      builder: (_) =>
          ProfilesScreen(connection: conn!, connManager: connManager),
    ),
    // The server's coding agents (Claude, Codex…): switched on and
    // configured here, without a terminal.
    HermesToolDestination(
      id: 'agents',
      group: groupServer,
      icon: HIcons.smart_toy_outlined,
      label: strings.agtTitle,
      subtitle: strings.agtSubtitle,
      enabled: enabled(),
      disabledReason: disabledReason(),
      builder: (_) => AgentsSettingsScreen(connection: conn!),
    ),
    HermesToolDestination(
      id: 'logs',
      group: groupServer,
      icon: HIcons.receipt_long_outlined,
      label: strings.drawerActivity,
      enabled: enabled(capabilities.logsRead),
      disabledReason: disabledReason(capabilities.logsRead),
      builder: (_) => ActivityScreen(connection: conn!),
    ),
    settingsSection(
      id: 'maintenance',
      group: groupServer,
      icon: HIcons.build_outlined,
      section: SettingsSection.system,
    ),
    // The guided tours teach the app: help, not its look (it was in Aspecto).
    HermesToolDestination(
      id: 'tour',
      group: groupHelp,
      icon: HIcons.tour_outlined,
      label: strings.gt1215SettingsTitle,
      subtitle: strings.gt1215SettingsSubtitle,
      enabled: enabled(),
      disabledReason: disabledReason(),
      builder: (_) =>
          GuidedToursScreen(connection: conn!, connManager: connManager),
    ),
    HermesToolDestination(
      id: 'about',
      group: groupHelp,
      icon: HIcons.info_outline_rounded,
      label: strings.navAboutHelp,
      builder: (_) => const AboutScreen(),
    ),
  ];
}
