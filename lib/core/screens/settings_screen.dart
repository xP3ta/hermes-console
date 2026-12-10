import 'package:hermes_android/core/design/hicons.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_localizations.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../services/startup_destination.dart';
import '../services/chat_display_prefs.dart';
import '../services/dock_preferences_store.dart';

import 'package:http/http.dart' as http;

import '../app_header_title.dart';
import 'cache_settings_screen.dart';
import '../services/active_chat_service.dart';
import '../services/chat_draft_store.dart';
import '../services/connection_manager.dart';
import '../services/active_profile_scope.dart';
import '../widgets/profile_scope.dart';

import '../services/local_transcript_store.dart';
import '../settings/settings_deep_link.dart';
import '../settings/settings_list_detail.dart';
import '../settings/settings_sections.dart';
import '../services/session_deletion.dart';
import '../services/turn_outbox_store.dart';
import '../theme/app_theme.dart';
import '../theme/hermes_tokens.dart';
import '../theme/motion.dart';
import '../theme/readable_ink.dart';
import '../theme/text_scale.dart';
import '../theme/theme_profile_adapter.dart';
import '../theme/theme_profile_store.dart';
import '../utils/api_error.dart';
import '../utils/transport_privacy.dart';

import '../services/hermes_update_preferences.dart';
import '../services/hermes_update_monitor.dart';
import '../services/hermes_update_probes.dart';
import '../../main.dart';
import '../widgets/general_dock_shell.dart';
import '../widgets/dock_scroll_clearance.dart';
import '../widgets/hermes_notice.dart';
import '../widgets/hermes_ui.dart';
import '../widgets/hermes_update_card.dart';
import '../widgets/read_only.dart';
import '../widgets/hermes_drawer.dart' show buildConnectorsHub;
import 'about_screen.dart';
import 'lock_screen.dart';
import 'gateway_manager_screen.dart';
import 'instance_edit_screen.dart';
import 'models_screen.dart';
import 'messaging_pairing_screen.dart';
import 'messaging_platforms_screen.dart';
import 'permissions_screen.dart';
import 'server_check_screen.dart';
import 'vault_screen.dart';
import 'security_info_screen.dart';
import 'look_feel_screen.dart';
import '../theme/look_feel.dart';
import 'gesture_dock_settings_screen.dart';
import 'notification_settings_screen.dart';
import 'voice_settings_screen.dart';

import 'package:package_info_plus/package_info_plus.dart';

import '../services/message_reaction_prefs.dart';
import '../services/motion_prefs.dart';
import '../services/chat_wallpaper_store.dart';
import '../services/link_opening_prefs.dart';
import '../services/session_swipe_prefs.dart';
import '../widgets/hermes_app_bar.dart';
import 'backup_restore_screen.dart';
import '../widgets/diagnostic_bundle_tile.dart';
import '../widgets/install_source_section.dart';
import '../widgets/chat/embeds/embed_consent_store.dart';
import '../design/content.dart' show HermesToggleRow;
import '../design/hermes_design.dart'
    show
        HermesDialogAction,
        HermesDialogActionStyle,
        showHermesDialog,
        showHermesDialogRoute;
import '../feedback/feedback_policy.dart';
import '../console_agents/ui/work/work_busy_input.dart'
    show WorkBusyInputSetting;
import '../console_agents/ui/work/work_resume_after_restart.dart'
    show WorkResumeAfterRestartSetting;
import 'characters/character_studio_screen.dart';
import 'characters/studio_ask_agent.dart';

/// Readable, localized label for a gateway platform state (`connected`…).
/// Unknown states are shown raw as a fallback (spec 028 A-026).
String gatewayPlatformStateLabel(Strings s, String state) => switch (state) {
  'connected' => s.i18n1215PlatformConnected,
  'disconnected' => s.i18n1215PlatformDisconnected,
  'connecting' => s.i18n1215PlatformConnecting,
  'error' => s.i18n1215PlatformError,
  'starting' => s.i18n1215PlatformStarting,
  'stopped' => s.i18n1215PlatformStopped,
  _ => state,
};

/// Estado del único canal que consume Hermes Console.
///
/// `/api/status` también publica conectores de terceros configurados en el
/// servidor. No forman parte de esta aplicación y no deben aparecer como un
/// fallo de Hermes Console. La app se comunica exclusivamente por
/// `api_server`, por lo que la UI aplica una allowlist explícita.
Map<String, String> currentGatewayPlatformStates(Map<String, dynamic>? status) {
  final raw = status?['gateway_platforms'];
  if (raw is! Map) return const {};
  final result = <String, String>{};
  for (final entry in raw.entries) {
    if (entry.key.toString() != 'api_server') continue;
    final value = entry.value;
    final state = (value is Map ? value['state'] : value).toString();
    result['api_server'] = state;
  }
  return result;
}

/// Reserva inferior que necesita una lista scrolleable para que el dock
/// flotante no le tape el final.
///
/// El dock se pinta como overlay (ver `GeneralDockShell`: un `Stack` con el
/// `body` debajo y el `Dock` encima) y NO reserva hueco por sí mismo. Ajustes
/// no aplicaba ninguna reserva, así que su última sección ("Acerca de")
/// quedaba detrás del dock (confirmado en dispositivo real). El cálculo es el
/// mismo que ya usa Inicio: alto de la barra (48) + su separación del borde
/// (12) + el `lift` máximo del estilo "Flotante" (6) + el inset seguro
/// inferior del sistema + un margen de aire.
///
/// Con el interruptor global "Usar dock flotante" apagado el dock no existe,
/// así que no se reserva nada: dejar el hueco muerto sería el bug opuesto.
@visibleForTesting
double dockScrollReservation(BuildContext context, {required bool useDock}) =>
    !useDock
    ? 0
    : DockScrollClearance.maybeOf(context) ??
          48 + 12 + 6 + MediaQuery.paddingOf(context).bottom + 16;

/// Presentación de la fila de temas en Ajustes. Mantenerla pura evita que un
/// id personalizado pase por `presetById` y se anuncie falsamente como Amber.
final class SettingsThemePresentation {
  final String name;
  final HermesThemeColors colors;
  final int total;

  const SettingsThemePresentation({
    required this.name,
    required this.colors,
    required this.total,
  });
}

SettingsThemePresentation settingsThemePresentation(
  ThemeProfileStoreSnapshot snapshot,
) {
  final custom = snapshot.customById(snapshot.activeProfileId);
  final preset = AppTheme.presetById(snapshot.activeProfileId);
  return SettingsThemePresentation(
    name: custom?.name ?? preset.name,
    colors: custom == null
        ? preset.colors
        : ThemeProfileAdapter.colorsFromProfile(custom),
    total: AppTheme.familyCount + snapshot.customProfiles.length,
  );
}

class SettingsScreen extends StatelessWidget {
  final SavedConnection connection;
  final ConnectionManager connManager;
  @visibleForTesting
  final Future<bool> Function()? verifyHistoryCleanupForTesting;
  const SettingsScreen({
    required this.connection,
    required this.connManager,
    @visibleForTesting this.verifyHistoryCleanupForTesting,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    // El título hereda el titleTextStyle del tema (mono bold accentHover),
    // igual que Voz y Notificaciones: sin estilos locales (spec 028 A-203).
    //
    // La pantalla se reconstruye al cambiar la instancia ACTIVA (mismo patrón
    // que HomeDashboardScreen) y también ante ediciones materiales de una
    // instancia con el mismo id. La revisión forma parte de la key de
    // autocompresión para cerrar el cliente anterior y volver a cargar URL,
    // auth, permisos y schema sin tener que reabrir Ajustes.
    return _ActiveSettingsConnection(
      connection: connection,
      connManager: connManager,
      builder: (context, conn) => SettingsListDetail(
        rowsFor: (context, section) => _sectionRows(context, conn, section),
        scaffold: (context, body) => _buildScaffold(context, conn, body),
        list: (context, scroll) => _buildList(context, conn, scroll),
      ),
    );
  }

  Widget _buildScaffold(
    BuildContext context,
    SavedConnection conn,
    Widget body,
  ) {
    return Scaffold(
      appBar: HermesAppBar(title: Text(Strings.of(context).setTitle)),
      // Ajustes es una pantalla de navegación de nivel superior alcanzable
      // en 1 salto desde Inicio: sin el dock aquí, el usuario lo veía
      // "desaparecer" al salir de Inicio/Mission Control (bug confirmado en
      // dispositivo real). `includeSettingsAction: false` evita apilar
      // Ajustes sobre sí misma si el usuario toca el propio item.
      body: GeneralDockShell(
        connection: conn,
        connManager: connManager,
        pet: false,
        includeSettingsAction: false,
        // Expanded windows: categories and page side by side over the full
        // width beside the rail.
        paneLayout: true,
        bodyBuilder: (_, _) => body,
      ),
    );
  }

  /// The rows of one Settings category, exactly as the phone list shows
  /// them. The tablet list-detail shows one category at a time with the same
  /// rows, built with the right pane's context so their pages open there.
  List<Widget> _sectionRows(
    BuildContext context,
    SavedConnection conn,
    SettingsSection section,
  ) => settingsSectionRows(
    context,
    conn,
    connManager,
    section,
    verifyHistoryCleanupForTesting: verifyHistoryCleanupForTesting,
  );

  Widget _buildList(
    BuildContext context,
    SavedConnection conn,
    ScrollController scroll,
  ) {
    // El dock se pinta ENCIMA de este cuerpo, así que la lista tiene que
    // reservar su hueco o la última sección ("Acerca de") queda detrás de
    // la barra. `ListenableBuilder` es necesario porque el interruptor
    // "Usar dock flotante" vive en esta misma pantalla: al apagarlo la
    // reserva debe desaparecer sin salir y volver a entrar.
    return ListenableBuilder(
      listenable: DockPreferencesController.instance.listenable,
      builder: (context, _) => ListView(
        clipBehavior: hermesUnderHeader,
        controller: scroll,
        padding: EdgeInsets.fromLTRB(
          HermesSpace.x4,
          0,
          HermesSpace.x4,
          dockScrollReservation(
            context,
            useDock: DockPreferencesController.instance.value.useDock,
          ),
        ),
        // Orden de secciones: de lo esencial (a qué instancia hablas) a lo
        // avanzado, con voz y notificaciones como apartados propios en vez
        // de filas sueltas dentro de "chat" (spec 028 U-08).
        // Built sections stay alive: at the bottom of this bouncing list a
        // section on the cache edge was disposed and rebuilt over and over,
        // re-running its async check and changing its height each time,
        // and the screen never stopped drawing frames.
        children: _keptAlive([
          for (final section in SettingsSection.values)
            ..._sectionRows(context, conn, section),
        ]),
      ),
    );
  }
}

/// Resolves the instance Settings shows and rebuilds when it changes.
///
/// The screens that show Settings are rebuilt when the ACTIVE instance
/// changes (same pattern as HomeDashboardScreen) and on material edits of an
/// instance with the same id. The revision is part of the key of the
/// auto-compression tile, so the old client is closed and URL, auth,
/// permissions and schema load again without reopening Settings. «Todos los
/// ajustes» and the screen of one section share this, so neither can lag
/// behind the other.
class _ActiveSettingsConnection extends StatelessWidget {
  const _ActiveSettingsConnection({
    required this.connection,
    required this.connManager,
    required this.builder,
  });

  final SavedConnection connection;
  final ConnectionManager connManager;
  final Widget Function(BuildContext context, SavedConnection conn) builder;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: connManager.activeConnectionId,
      builder: (context, activeId, _) {
        final id =
            activeId ??
            connManager.prefs.getString(ConnectionManager.lastConnKey) ??
            connection.id;
        return ValueListenableBuilder<int>(
          valueListenable: connManager.activeProfileRevisionFor(id),
          builder: (context, _, _) {
            return ValueListenableBuilder<int>(
              valueListenable: connManager.connectionsRevision,
              builder: (context, _, _) {
                return ValueListenableBuilder<int>(
                  valueListenable: connManager.connectionRevisionFor(id),
                  builder: (context, _, _) {
                    // The per-connection revision deliberately arrives before
                    // the global revision. Resolve from persisted state here,
                    // rather than retaining the connection captured by the
                    // outer builder, so the first replacement repository has
                    // the new endpoint/auth/read-only metadata.
                    final matches = connManager.getConnections().where(
                      (candidate) => candidate.id == id,
                    );
                    final conn = matches.isEmpty ? connection : matches.first;
                    return builder(context, conn);
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

/// One section of Settings on a screen of its own: its title in the app bar,
/// its back arrow, and only its cards. It is the same rows «Todos los
/// ajustes» list shows for that section ([settingsSectionRows]), so no preference
/// is lost or kept twice. [embedded] shows just the cards under a title, for
/// the detail pane of a wide window (the pane has its own chrome).
class SettingsSectionScreen extends StatelessWidget {
  const SettingsSectionScreen({
    required this.section,
    required this.connection,
    required this.connManager,
    this.embedded = false,
    this.verifyHistoryCleanupForTesting,
    super.key,
  });

  final SettingsSection section;
  final SavedConnection connection;
  final ConnectionManager connManager;
  final bool embedded;
  @visibleForTesting
  final Future<bool> Function()? verifyHistoryCleanupForTesting;

  @override
  Widget build(BuildContext context) {
    return _ActiveSettingsConnection(
      connection: connection,
      connManager: connManager,
      builder: (context, conn) {
        final title = settingsSectionScreenTitle(Strings.of(context), section);
        if (embedded) return _body(context, conn, title: title);
        return Scaffold(
          appBar: HermesAppBar(title: Text(title)),
          body: GeneralDockShell(
            connection: conn,
            connManager: connManager,
            pet: false,
            includeSettingsAction: false,
            bodyBuilder: (_, _) => _body(context, conn),
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context, SavedConnection conn, {String? title}) {
    final rows = settingsSectionRows(
      context,
      conn,
      connManager,
      section,
      verifyHistoryCleanupForTesting: verifyHistoryCleanupForTesting,
      header: false,
    );
    return ListenableBuilder(
      listenable: DockPreferencesController.instance.listenable,
      builder: (context, _) => ListView(
        key: ValueKey('settings-section-screen-${section.name}'),
        clipBehavior: hermesUnderHeader,
        padding: EdgeInsets.fromLTRB(
          HermesSpace.x4,
          HermesSpace.x4,
          HermesSpace.x4,
          // Embedded in a pane there is no floating bar to clear.
          title != null
              ? HermesSpace.x6
              : dockScrollReservation(
                  context,
                  useDock: DockPreferencesController.instance.value.useDock,
                ),
        ),
        children: _keptAlive([
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: HermesSpace.x3),
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  key: const ValueKey('settings-section-pane-title'),
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: Theme.of(context).hermes.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ...rows,
        ]),
      ),
    );
  }
}

/// The screen that shows [section] and only it. Voice and Notifications have
/// had screens of their own since before, and Aspecto is [LookFeelScreen]
/// (L7: one screen for the whole look); the rest is [SettingsSectionScreen].
/// This is the one place that says where a section lives: the rows of
/// Ajustes, the wide-window pane and [openSettingsSection] (the deep link) all
/// go through it.
Widget settingsSectionScreen({
  required SettingsSection section,
  required SavedConnection connection,
  required ConnectionManager connManager,
  bool embedded = false,
}) => switch (section) {
  SettingsSection.appearance => LookFeelScreen(
    connection: connection,
    connManager: connManager,
  ),
  SettingsSection.voice => VoiceSettingsScreen(connection: connection),
  SettingsSection.notifications => const NotificationSettingsScreen(),
  _ => SettingsSectionScreen(
    section: section,
    connection: connection,
    connManager: connManager,
    embedded: embedded,
  ),
};

/// Opens the screen of [section]: where every request for a part of Settings
/// ends (a notification, a widget or a search result), instead of the whole
/// list scrolled to it.
Future<void> openSettingsSection(
  BuildContext context, {
  required SettingsSection section,
  required SavedConnection connection,
  required ConnectionManager connManager,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => settingsSectionScreen(
      section: section,
      connection: connection,
      connManager: connManager,
    ),
  ),
);

/// The rows of one Settings section, built once for every place that shows
/// it: the phone list of «Todos los ajustes» (every section in a row), the
/// tablet detail pane and the section's own screen
/// ([SettingsSectionScreen]). One builder, so a preference lives in one place
/// and never in two. [header] false leaves out the section's title row (the
/// screen that shows only this section has it in its app bar).
List<Widget> settingsSectionRows(
  BuildContext context,
  SavedConnection conn,
  ConnectionManager connManager,
  SettingsSection section, {
  Future<bool> Function()? verifyHistoryCleanupForTesting,
  bool header = true,
}) => switch (section) {
  SettingsSection.connection => [
    if (header) _SectionHeader(Strings.of(context).setSecConnection),
    SettingsDeepLinkTarget(
      section: SettingsSection.connection,
      child: _ConnectionCard(connection: conn, connManager: connManager),
    ),
  ],
  // Aspecto is one screen ([LookFeelScreen]) with every control of the look
  // once (L7). Here, in the list, it is the one row that opens it; its
  // controls are not repeated.
  SettingsSection.appearance => [
    if (header) _SectionHeader(Strings.of(context).setSecAppearance),
    SettingsDeepLinkTarget(
      section: SettingsSection.appearance,
      child: HermesGroup(
        children: [_ThemesEntry(connection: conn, connManager: connManager)],
      ),
    ),
  ],
  SettingsSection.chat => [
    if (header) _SectionHeader(Strings.of(context).setSecChat),
    SettingsDeepLinkTarget(
      section: SettingsSection.chat,
      child: HermesGroup(
        children: [
          _ActiveModelTile(
            key: ValueKey((
              conn.id,
              connManager.connectionRevisionFor(conn.id).value,
            )),
            connection: conn,
            profileScope: ActiveProfileScope.of(connManager, conn.id),
          ),
          ListenableBuilder(
            listenable: MessageReactionPrefs.shared,
            builder: (context, _) => HermesToggleRow(
              key: const ValueKey('settings-reactions'),
              icon: HIcons.add_reaction_outlined,
              title: Strings.of(context).reactSettingsTitle,
              subtitle: Strings.of(context).reactSettingsSubtitle,
              value: MessageReactionPrefs.shared.enabled,
              onChanged: MessageReactionPrefs.shared.setEnabled,
            ),
          ),
          // The row gesture of Conversaciones: right swipes pin unless the
          // reader would rather they archived, the gesture a conversation
          // list is expected to have. One gesture, one choice.
          ListenableBuilder(
            listenable: SessionSwipePrefs.shared,
            builder: (context, _) => HermesToggleRow(
              key: const ValueKey('settings-swipe-archive'),
              icon: HIcons.archive_outlined,
              title: Strings.of(context).slSwipeArchiveTitle,
              subtitle: Strings.of(context).slSwipeArchiveSubtitle,
              value: SessionSwipePrefs.shared.archivesOnSwipe,
              onChanged: SessionSwipePrefs.shared.setArchivesOnSwipe,
            ),
          ),
          ListenableBuilder(
            listenable: EmbedConsentStore.shared,
            builder: (context, _) => HermesToggleRow(
              key: const ValueKey('settings-auto-show-cards'),
              icon: HIcons.language_rounded,
              title: Strings.of(context).htmlPreviewAutoTitle,
              subtitle: Strings.of(context).htmlPreviewAutoSubtitle,
              value: EmbedConsentStore.shared.autoShowCards,
              onChanged: EmbedConsentStore.shared.setAutoShowCards,
            ),
          ),
          ListenableBuilder(
            listenable: MotionPrefs.shared,
            builder: (context, _) => HermesToggleRow(
              key: const ValueKey('settings-hold-replies'),
              icon: HIcons.hourglass_empty_rounded,
              title: Strings.of(context).setHoldRepliesTitle,
              subtitle: Strings.of(context).setHoldRepliesSubtitle,
              value: MotionPrefs.shared.holdReplies,
              onChanged: MotionPrefs.shared.setHoldReplies,
            ),
          ),
          // A link of a conversation stays with the conversation by default;
          // this is the opt-in for links that need the person's own sessions.
          ListenableBuilder(
            listenable: LinkOpeningPrefs.shared,
            builder: (context, _) => HermesToggleRow(
              key: const ValueKey('settings-links-outside'),
              icon: HIcons.open_in_browser_rounded,
              title: Strings.of(context).linkOpenOutsideTitle,
              subtitle: Strings.of(context).linkOpenOutsideDesc,
              value: LinkOpeningPrefs.shared.opensOutside,
              onChanged: LinkOpeningPrefs.shared.setOpenOutside,
            ),
          ),
          // The typing cursor is how a reply looks while it streams: a chat
          // preference, so it is here and not with the look of the app.
          _StreamingCursorTile(),
        ],
      ),
    ),
    // A thread's box (mock v2/01-compositor-steer): steer or queue what is
    // written while its agent works.
    _SectionHeader(Strings.of(context).hilCmpSection),
    // L5: T3's «Continue after restart» (off: a «Continuar» row instead).
    const HermesGroup(
      children: [WorkBusyInputSetting(), WorkResumeAfterRestartSetting()],
    ),
    // The official app's «In New Chats»: what every chat shows between
    // messages until it is changed in that chat's own settings.
    _SectionHeader(Strings.of(context).setNewChatsTitle),
    _NewChatsDisplayGroup(),
  ],
  SettingsSection.voice => [
    if (header) _SectionHeader(Strings.of(context).voiceTitle),
    SettingsDeepLinkTarget(
      section: SettingsSection.voice,
      child: HermesGroup(children: [_VoiceTile(connection: conn)]),
    ),
  ],
  SettingsSection.notifications => [
    if (header) _SectionHeader(Strings.of(context).notifTitle),
    SettingsDeepLinkTarget(
      section: SettingsSection.notifications,
      child: HermesGroup(children: [_NotificationsTile()]),
    ),
  ],
  SettingsSection.security => [
    if (header) _SectionHeader(Strings.of(context).setSecSecurity),
    SettingsDeepLinkTarget(
      section: SettingsSection.security,
      child: HermesGroup(
        children: [
          HermesNavRow(
            key: const ValueKey('settings-security-info'),
            icon: HIcons.shield_outlined,
            title: Strings.of(context).setSecurity,
            subtitle: Strings.of(context).setSecuritySub,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => SecurityInfoScreen(connManager: connManager),
              ),
            ),
          ),
          HermesNavRow(
            icon: HIcons.verified_user_outlined,
            title: Strings.of(context).setPermissions,
            subtitle: Strings.of(context).setPermissionsSub,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => PermissionsScreen(connection: conn),
              ),
            ),
          ),
          // «Conectores» (owner, 28 nov: «debe haber un apartado en
          // ajustes»): the same page as the menu, the profile hub and
          // Hilos ⋯ → Conexiones open, for the profile these Settings show.
          HermesNavRow(
            key: const ValueKey('settings-connectors'),
            icon: HIcons.hub_outlined,
            title: Strings.of(context).connTitle,
            subtitle: Strings.of(context).connSettingsSub,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => buildConnectorsHub(
                  connection: conn,
                  connManager: connManager,
                ),
              ),
            ),
          ),
          // Desktop's Messaging page: the platforms the bot of the profile
          // these Settings show can be reached on, their setup, and who may
          // message it on each.
          HermesNavRow(
            key: const ValueKey('settings-messaging'),
            icon: HIcons.forum_outlined,
            title: Strings.of(context).msgPlatTitle,
            subtitle: Strings.of(context).msgPlatSubtitle,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => MessagingPlatformsScreen(
                  connection: conn,
                  profile: connManager.credentialProfileFor(conn.id),
                ),
              ),
            ),
          ),
          // The same pending and approved users, every platform on one
          // page.
          HermesNavRow(
            key: const ValueKey('settings-messaging-pairing'),
            icon: HIcons.group_add_outlined,
            title: Strings.of(context).msgPairTitle,
            subtitle: Strings.of(context).msgPairSubtitle,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => MessagingPairingScreen(
                  connection: conn,
                  profile: connManager.credentialProfileFor(conn.id),
                ),
              ),
            ),
          ),
          // Hermes Desktop's Settings → Passwords & Logins: the server's
          // vault of the profile these Settings show.
          HermesNavRow(
            key: const ValueKey('settings-vault'),
            icon: HIcons.key_outlined,
            title: Strings.of(context).vltSettingsTitle,
            subtitle: Strings.of(context).vltSettingsSubtitle,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => VaultScreen(
                  connection: conn,
                  profile: Session.profileOwner(
                    connManager.activeProfileFor(conn.id),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  ],
  SettingsSection.system => [
    if (header) _SectionHeader(Strings.of(context).setSecSystem),
    SettingsDeepLinkTarget(
      section: SettingsSection.system,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MaintenanceSection(
            key: ValueKey('maint-${conn.id}'),
            connection: conn,
            connManager: connManager,
          ),
          // Desktop's Maintenance panel: `hermes doctor` and `hermes security
          // audit` spawn processes on the server, so a read-only instance
          // does not offer them.
          if (!conn.readOnly) ...[
            const SizedBox(height: 12),
            HermesGroup(
              children: [
                for (final check in ServerCheck.values)
                  HermesNavRow(
                    key: ValueKey('settings-check-${check.actionName}'),
                    icon: switch (check) {
                      ServerCheck.doctor => HIcons.monitor_heart_outlined,
                      ServerCheck.securityAudit => HIcons.security_outlined,
                    },
                    title: check.title(Strings.of(context)),
                    subtitle: check.subtitle(Strings.of(context)),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ServerCheckScreen(
                          check: check,
                          connection: conn,
                          profile: Session.profileOwner(
                            connManager.activeProfileFor(conn.id),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    ),
  ],
  SettingsSection.data => [
    if (header) _SectionHeader(Strings.of(context).setSecData),
    ..._stackedCards([
      SettingsDeepLinkTarget(
        section: SettingsSection.data,
        child: HermesGroup(
          children: [
            if (!conn.readOnly)
              HermesNavRow(
                key: const ValueKey('settings-backup'),
                icon: HIcons.settings_backup_restore_rounded,
                title: Strings.of(context).backupTitle,
                subtitle: Strings.of(context).backupSubtitle,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => BackupRestoreScreen(
                      connection: conn,
                      profile: Session.profileOwner(
                        connManager.activeProfileFor(conn.id),
                      ),
                      onOpenSecurity: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              SecurityInfoScreen(connManager: connManager),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (context
                    .findAncestorStateOfType<HermesAppState>()
                    ?.activeChats
                    .coldStartStore
                    ?.settings !=
                null)
              HermesNavRow(
                key: const ValueKey('settings-cache'),
                icon: HIcons.storage_rounded,
                title: Strings.of(context).cacheTitle,
                subtitle: Strings.of(context).cacheSubtitle,
                onTap: () {
                  final store = context
                      .findAncestorStateOfType<HermesAppState>()
                      ?.activeChats
                      .coldStartStore;
                  final cacheSettings = store?.settings;
                  if (store == null || cacheSettings == null) return;
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CacheSettingsScreen(
                        store: store,
                        settings: cacheSettings,
                      ),
                    ),
                  );
                },
              ),
            DiagnosticBundleTile(
              controller: DiagnosticBundleController(manager: connManager),
            ),
          ],
        ),
      ),
      HistoryCleanupSection(
        key: ValueKey('history-cleanup-${conn.id}'),
        connection: conn,
        connManager: connManager,
        verifyHistoryCleanupForTesting: verifyHistoryCleanupForTesting,
      ),
      _OrphanDataTile(connManager: connManager),
    ]),
  ],
  SettingsSection.about => [
    if (header) _SectionHeader(Strings.of(context).setSecAbout),
    SettingsDeepLinkTarget(section: SettingsSection.about, child: _AboutCard()),
    // The panel above has 3 dp of margin of its own; the group below none.
    const SizedBox(height: settingsCardGap - 3),
    const InstallSourceSection(),
    const SizedBox(height: 24),
  ],
};

/// The gap between two cards (or groups) of one section. Every sibling pair
/// in Settings is this far apart; before, the groups of the data section had
/// no gap at all and their borders and shadows touched.
const double settingsCardGap = HermesSpace.x3;

/// A [HermesPanel] already brings 3 dp of margin on each side, so between two
/// panels this much more makes the same [settingsCardGap] the groups have.
const double _panelGap = settingsCardGap - 6;

/// [cards] one under the other with [settingsCardGap] between them.
List<Widget> _stackedCards(List<Widget> cards) => [
  for (var i = 0; i < cards.length; i++) ...[
    if (i > 0) const SizedBox(height: settingsCardGap),
    cards[i],
  ],
];

List<Widget> _keptAlive(List<Widget> sections) => [
  for (final section in sections) _KeptAliveSection(child: section),
];

class _KeptAliveSection extends StatefulWidget {
  const _KeptAliveSection({required this.child});

  final Widget child;

  @override
  State<_KeptAliveSection> createState() => _KeptAliveSectionState();
}

class _KeptAliveSectionState extends State<_KeptAliveSection>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _NewChatsDisplayGroup extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final defaults = ChatDisplayDefaults.shared;
    final group = ListenableBuilder(
      listenable: defaults,
      builder: (context, _) => HermesGroup(
        children: [
          HermesToggleRow(
            key: const ValueKey('settings-new-chats-tool-calls'),
            icon: HIcons.build_outlined,
            title: s.chatDisplayToolCalls,
            subtitle: s.chatDisplayToolCallsDesc,
            value: defaults.show(ChatDisplayCategory.toolCalls),
            onChanged: (value) =>
                defaults.setShow(ChatDisplayCategory.toolCalls, value),
          ),
          HermesToggleRow(
            key: const ValueKey('settings-new-chats-memory'),
            icon: HIcons.psychology_outlined,
            title: s.chatDisplayMemory,
            subtitle: s.chatDisplayMemoryDesc,
            value: defaults.show(ChatDisplayCategory.memoryUpdates),
            onChanged: (value) =>
                defaults.setShow(ChatDisplayCategory.memoryUpdates, value),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        group,
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: HermesSpace.x1,
            top: HermesSpace.x2,
            end: HermesSpace.x1,
          ),
          child: Text(
            s.setNewChatsNote,
            key: const ValueKey('settings-new-chats-note'),
            style: HermesType.support.copyWith(color: colors.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return HermesSectionHeader(
      title,
      padding: const EdgeInsets.fromLTRB(2, 22, 2, 10),
    );
  }
}

/// Contenedor único de una sección: UNA superficie sutil con las filas
/// separadas por líneas finas, en vez de una caja por ajuste. Es la base del
/// look minimalista (menos cajas, más aire y jerarquía limpia).
/// Campo de preferencia (sin caja propia): título + nota breve + selector. Va
/// dentro de un [HermesGroup]; el aire y los separadores los pone el grupo.
class _PrefField extends StatelessWidget {
  final String title;
  final String? caption;
  final Widget child;
  const _PrefField({
    required this.title,
    this.caption,
    required this.child,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x4,
        14,
        HermesSpace.x3,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: HermesType.bodySize,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          if (caption case final caption?) ...[
            const SizedBox(height: 2),
            Text(
              caption,
              style: TextStyle(fontSize: 12, color: colors.textSecondary),
            ),
          ],
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

/// Opción seleccionable SIN borde: la elegida lleva un relleno sutil de acento;
/// las demás son solo texto. Mucho menos ruido que un chip con borde por opción.
class _Choice extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  /// How much accent fills the chosen option.
  static const double fill = 0.16;

  /// The chosen label: the readable accent ink, kept at 4.5:1 on its own
  /// accent fill over any surface of the theme.
  static Color selectedInk(HermesThemeColors colors) => readableInkOnTint(
    colors.accentText,
    colors.accent.withValues(alpha: fill),
    colors,
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    // TalkBack necesita rol y estado: sin esto solo lee la etiqueta y no hay
    // forma de saber cuál está elegida. El target táctil sube a ≥48dp sin
    // engordar la píldora visual (spec 028 A-106).
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Center(
            widthFactor: 1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              decoration: BoxDecoration(
                color: selected
                    ? colors.accent.withValues(alpha: fill)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? selectedInk(colors) : colors.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The row of the list that opens Aspecto ([LookFeelScreen]), with a swatch
/// of the colours in force.
class _ThemesEntry extends StatefulWidget {
  const _ThemesEntry({required this.connection, required this.connManager});

  final SavedConnection connection;
  final ConnectionManager connManager;

  @override
  State<_ThemesEntry> createState() => _ThemesEntryState();
}

class _ThemesEntryState extends State<_ThemesEntry> {
  Future<void> _open() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LookFeelScreen(
          connection: widget.connection,
          connManager: widget.connManager,
        ),
      ),
    );
    if (mounted) setState(() {}); // refresca el nombre/preview al volver
  }

  @override
  Widget build(BuildContext context) {
    final root = context.findAncestorStateOfType<HermesAppState>();
    if (root == null) {
      final preset = AppTheme.presetById(AppTheme.defaultThemeId);
      return _buildEntry(
        context,
        activeName: preset.name,
        previewColors: preset.colors,
        total: AppTheme.familyCount,
      );
    }
    return ListenableBuilder(
      listenable: root.lookFeel,
      builder: (context, _) => ValueListenableBuilder(
        valueListenable: root.themeProfiles,
        builder: (context, snapshot, _) {
          final look = root.lookFeel.settings;
          if (look.derived) {
            // Look & Feel in force: its background and the derived colours.
            final brightness = Theme.of(context).brightness;
            return _buildEntry(
              context,
              activeName: lookFeelBackgroundName(
                Strings.of(context),
                look,
                brightness,
              ),
              previewColors: LookFeel.colors(look, brightness),
              total: AppTheme.familyCount,
            );
          }
          final presentation = settingsThemePresentation(snapshot);
          return _buildEntry(
            context,
            activeName: presentation.name,
            previewColors: presentation.colors,
            total: presentation.total,
          );
        },
      ),
    );
  }

  Widget _buildEntry(
    BuildContext context, {
    required String activeName,
    required HermesThemeColors previewColors,
    required int total,
  }) {
    final colors = Theme.of(context).hermes;
    return InkWell(
      key: const ValueKey('settings-appearance'),
      onTap: _open,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.x4,
          vertical: 14,
        ),
        child: Row(
          children: [
            // Mini-swatch del tema activo (compacto, sin overflow).
            _ThemeSwatch(colors: previewColors),
            const SizedBox(width: 15),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    Strings.of(context).lflTitle,
                    style: TextStyle(
                      fontSize: HermesType.bodySize,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  RichText(
                    text: TextSpan(
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                      children: [
                        TextSpan(text: Strings.of(context).setActivePrefix),
                        TextSpan(
                          text: activeName,
                          style: TextStyle(
                            color: colors.accentText,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        TextSpan(
                          text: Strings.of(context).setThemesAvailable(total),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(HIcons.chevron_right, size: 18, color: colors.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// Swatch compacto del tema: fondo + dot acento + dos barras de texto.
class _ThemeSwatch extends StatelessWidget {
  final HermesThemeColors colors;
  const _ThemeSwatch({required this.colors});

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      width: 84,
      height: 56,
      decoration: BoxDecoration(
        color: c.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.divider),
      ),
      padding: const EdgeInsets.all(9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: c.accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              _bar(c.accent, 30, 4),
            ],
          ),
          const SizedBox(height: 7),
          _bar(c.textPrimary, 54, 4),
          const SizedBox(height: 5),
          _bar(c.textSecondary, 38, 4),
        ],
      ),
    );
  }

  Widget _bar(Color color, double w, double h) => Container(
    width: w,
    height: h,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(2),
    ),
  );
}

class SettingsLanguageEntry extends StatefulWidget {
  const SettingsLanguageEntry({super.key});

  @override
  State<SettingsLanguageEntry> createState() => _SettingsLanguageEntryState();
}

class _SettingsLanguageEntryState extends State<SettingsLanguageEntry> {
  String _currentId() {
    final root = context.findAncestorStateOfType<HermesAppState>();
    return root?.localeId.value ?? AppLocales.defaultId;
  }

  Future<void> _select(String id) async {
    final root = context.findAncestorStateOfType<HermesAppState>();
    await root?.setLocaleId(id);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final current = _currentId();
    return _PrefField(
      title: Strings.of(context).setLanguage,
      caption: Strings.of(context).setLanguageNote,
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final o in AppLocales.all)
            _Choice(
              // "Sistema/System" se localiza; los idiomas concretos se muestran
              // siempre en su nombre nativo (Español, English).
              label: o.id == 'system'
                  ? Strings.of(context).setLanguageSystem
                  : o.label,
              selected: o.id == current,
              onTap: () => _select(o.id),
            ),
        ],
      ),
    );
  }
}

class _VoiceTile extends StatelessWidget {
  const _VoiceTile({required this.connection});

  final SavedConnection connection;

  @override
  Widget build(BuildContext context) {
    return HermesNavRow(
      icon: HIcons.record_voice_over_outlined,
      title: Strings.of(context).setVoiceTitle,
      subtitle: Strings.of(context).setVoice,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => VoiceSettingsScreen(connection: connection),
        ),
      ),
    );
  }
}

/// Interruptor GLOBAL (no por perfil, a diferencia de todo lo demás en
/// `DockSettingsScreen`): apaga por completo el dock flotante en toda la
/// app. Activado por defecto. Vive aquí, junto al resto de ajustes de
/// apariencia, en vez de dentro de Ajustes › Dock, porque "usar o no dock"
/// es una decisión previa a personalizarlo.
class SettingsUseDockTile extends StatelessWidget {
  const SettingsUseDockTile({super.key});

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final controller = DockPreferencesController.instance;
    return ListenableBuilder(
      listenable: controller.listenable,
      // `Material(type: transparency)`: ver el comentario equivalente en
      // `dock_settings_screen.dart` sobre `HermesGroup` + `HermesSwitchTile`
      // sin un `Material` propio de por medio.
      builder: (context, _) => Material(
        type: MaterialType.transparency,
        child: HermesSwitchTile(
          controlKey: const ValueKey('settings-use-dock'),
          title: strings.settingsUseDockTitle,
          subtitle: strings.settingsUseDockSubtitle,
          value: controller.value.useDock,
          onChanged: (value) => unawaited(controller.setUseDock(value)),
        ),
      ),
    );
  }
}

/// Ajustes › Apariencia › Fondo del chat: the owner's own photo under the
/// chat (one, local, never uploaded) and, with a photo, how much of it shows.
class ChatWallpaperTile extends StatefulWidget {
  const ChatWallpaperTile({super.key, this.store, this.pick});

  /// Defaults to [ChatWallpaperStore.shared].
  final ChatWallpaperStore? store;

  /// Defaults to the system photo picker ([pickChatWallpaperPhoto]).
  final Future<Uint8List?> Function()? pick;

  @override
  State<ChatWallpaperTile> createState() => _ChatWallpaperTileState();
}

class _ChatWallpaperTileState extends State<ChatWallpaperTile> {
  bool _picking = false;
  bool _failed = false;

  ChatWallpaperStore get _store => widget.store ?? ChatWallpaperStore.shared;

  Future<void> _choose() async {
    if (_picking) return;
    setState(() {
      _picking = true;
      _failed = false;
    });
    try {
      final bytes = await (widget.pick ?? pickChatWallpaperPhoto)();
      if (bytes == null || bytes.isEmpty) return;
      await _store.setPhoto(bytes);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final store = _store;
    final labels = {
      ChatWallpaperStrength.faint: strings.cwpStrengthFaint,
      ChatWallpaperStrength.medium: strings.cwpStrengthMedium,
      ChatWallpaperStrength.strong: strings.cwpStrengthStrong,
    };
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final image = store.image;
        final ratio = MediaQuery.devicePixelRatioOf(context);
        return Column(
          key: const ValueKey('settings-chat-wallpaper'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PrefField(
              title: strings.cwpTitle,
              caption: strings.cwpSubtitle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        key: const ValueKey('settings-chat-wallpaper-thumb'),
                        width: 40,
                        height: 64,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: colors.surfaceVariant,
                          borderRadius: BorderRadius.circular(HermesSpace.x1),
                          border: image == null
                              ? null
                              : Border.all(color: colors.divider),
                        ),
                        child: image == null
                            ? null
                            : Image(
                                image: ResizeImage(
                                  image,
                                  width: (40 * ratio).round(),
                                  height: (64 * ratio).round(),
                                  policy: ResizeImagePolicy.fit,
                                ),
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                excludeFromSemantics: true,
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Wrap(
                          spacing: HermesSpace.x1,
                          runSpacing: HermesSpace.x1,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            HermesSecondaryButton(
                              key: const ValueKey(
                                'settings-chat-wallpaper-choose',
                              ),
                              icon: HIcons.image_outlined,
                              label: image == null
                                  ? strings.cwpChoose
                                  : strings.cwpChange,
                              onTap: _picking
                                  ? null
                                  : () => unawaited(_choose()),
                            ),
                            if (image != null)
                              TextButton(
                                key: const ValueKey(
                                  'settings-chat-wallpaper-remove',
                                ),
                                onPressed: () => unawaited(store.clear()),
                                child: Text(
                                  strings.cwpRemove,
                                  style: TextStyle(color: colors.textSecondary),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_failed) ...[
                    const SizedBox(height: HermesSpace.x1),
                    Text(
                      strings.cwpError,
                      style: TextStyle(fontSize: 12, color: colors.error),
                    ),
                  ],
                ],
              ),
            ),
            if (image != null)
              _PrefField(
                key: const ValueKey('settings-chat-wallpaper-strength'),
                title: strings.cwpStrengthTitle,
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final entry in labels.entries)
                      _Choice(
                        label: entry.value,
                        selected: store.strength == entry.key,
                        onTap: () => unawaited(store.setStrength(entry.key)),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Ajustes › Aspecto: cursor opcional bajo la respuesta que llega.
class _StreamingCursorTile extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final prefs = MotionPrefs.shared;
    final labels = {
      StreamingCursorStyle.off: strings.motionCursorOff,
      StreamingCursorStyle.line: strings.motionCursorLine,
      StreamingCursorStyle.block: strings.motionCursorBlock,
      StreamingCursorStyle.underscore: strings.motionCursorUnderscore,
    };
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => _PrefField(
        key: const ValueKey('settings-streaming-cursor'),
        title: strings.motionCursorTitle,
        caption: strings.motionCursorCaption,
        child: Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final entry in labels.entries)
              _Choice(
                label: entry.value,
                selected: prefs.cursor == entry.key,
                onTap: () => unawaited(prefs.setCursor(entry.key)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Ajustes › Personajes: the character editor of the active profile.
class SettingsCharactersTile extends StatelessWidget {
  final SavedConnection connection;
  final ConnectionManager connManager;

  const SettingsCharactersTile({
    required this.connection,
    required this.connManager,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return HermesNavRow(
      key: const ValueKey('settings-characters'),
      icon: HIcons.face_outlined,
      title: strings.charactersTitle,
      subtitle: strings.charactersSettingsSubtitle,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) {
            final profile = connManager.activeProfileFor(connection.id);
            return CharacterStudioScreen(
              profileName: profile,
              connectionId: connection.id,
              askAgent: studioAskAgentFor(connection, profile),
            );
          },
        ),
      ),
    );
  }
}

class SettingsStartupDestinationTile extends StatefulWidget {
  const SettingsStartupDestinationTile({super.key});

  @override
  State<SettingsStartupDestinationTile> createState() =>
      _SettingsStartupDestinationTileState();
}

class _SettingsStartupDestinationTileState
    extends State<SettingsStartupDestinationTile> {
  StartupDestination? _destination;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final loaded = await StartupDestinationStore.load();
    if (!mounted) return;
    setState(() => _destination = loaded);
  }

  Future<void> _set(bool openBots) async {
    final next = openBots ? StartupDestination.bots : StartupDestination.home;
    setState(() => _destination = next);
    await StartupDestinationStore.save(next);
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return Material(
      type: MaterialType.transparency,
      child: HermesSwitchTile(
        controlKey: const ValueKey('settings-startup-bots'),
        title: strings.settingsStartupBotsTitle,
        subtitle: strings.settingsStartupBotsSubtitle,
        value: _destination == StartupDestination.bots,
        onChanged: _destination == null ? null : (v) => unawaited(_set(v)),
      ),
    );
  }
}

/// Ajustes › Dock: the dock's own settings (solid surface, hiding it, its
/// items). Whether there is a dock at all is the switch above it.
class SettingsDockTile extends StatelessWidget {
  const SettingsDockTile({super.key});

  @override
  Widget build(BuildContext context) {
    return HermesNavRow(
      key: const ValueKey('settings-dock'),
      icon: HIcons.dashboard_customize_outlined,
      title: Strings.of(context).dockSettingsTitle,
      subtitle: Strings.of(context).dockSettingsSubtitle,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const GestureDockSettingsScreen()),
      ),
    );
  }
}

class _NotificationsTile extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return HermesNavRow(
      icon: HIcons.notifications_active_outlined,
      title: Strings.of(context).setNotifications,
      subtitle: Strings.of(context).setNotificationsSub,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const NotificationSettingsScreen()),
      ),
    );
  }
}

class SettingsHeaderTitleField extends StatelessWidget {
  const SettingsHeaderTitleField({super.key});

  Future<void> _edit(BuildContext context, String current) async {
    final colors = Theme.of(context).hermes;
    // showDialog + TextField → pantallazo rojo (_dependents.isEmpty).
    // Se usa ruta dedicada como workaround.
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (ctx) =>
            _HeaderTitleEditScreen(initial: current, colors: colors),
      ),
    );
    if (result == null || !context.mounted) return;
    final prefs = await SharedPreferences.getInstance();
    if (!context.mounted) return;
    // Una sola fuente reactiva para la fila y para Home/Sesiones/Chat. Antes
    // Ajustes mantenía una copia en un TextEditingController: la carga async no
    // reconstruía el Text y podía seguir mostrando HERMES CONSOLE aunque la
    // cabecera ya hubiese cambiado correctamente.
    await setHeaderTitle(prefs, result);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return ValueListenableBuilder<String>(
      valueListenable: headerTitleNotifier,
      builder: (context, title, _) => InkWell(
        onTap: () => _edit(context, title),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x4,
            vertical: 15,
          ),
          child: Row(
            children: [
              Icon(
                HIcons.drive_file_rename_outline_rounded,
                size: 20,
                color: colors.textSecondary,
              ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Strings.of(context).setHeaderTitle,
                      style: TextStyle(
                        fontSize: HermesType.bodySize,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.accentText,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(HIcons.edit_outlined, size: 16, color: colors.textDisabled),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConnectionCard extends StatelessWidget {
  final SavedConnection connection;
  final ConnectionManager connManager;
  const _ConnectionCard({required this.connection, required this.connManager});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final strings = Strings.of(context);
    final radius = BorderRadius.circular(HermesRadius.row);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Featured card (informational, not navigable): the brand, which
        // instance is active and where it lives, over an accent gradient.
        Container(
          key: const ValueKey('settings-instance-card'),
          margin: const EdgeInsets.only(bottom: HermesSpace.x3),
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x4,
            vertical: 15,
          ),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: colors.accent.withValues(alpha: .45)),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                colors.accent.withValues(alpha: .42),
                colors.accent.withValues(alpha: .14),
              ],
            ),
          ),
          child: Row(
            children: [
              Icon(HIcons.dns_outlined, size: 22, color: colors.textPrimary),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      strings.screenSettingsBrand,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: HermesType.bodySize,
                        fontWeight: FontWeight.w700,
                        letterSpacing: .4,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            '${strings.drawerActiveInstance} · '
                            '${connection.label}',
                            maxLines: labelMaxLines(context),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: colors.textPrimary.withValues(alpha: .85),
                            ),
                          ),
                        ),
                        if (connection.readOnly) ...[
                          const SizedBox(width: 8),
                          const ReadOnlyBadge(compact: true),
                        ],
                      ],
                    ),
                    Text(
                      connection.baseUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        HermesGroup(
          children: [
            HermesNavRow(
              icon: HIcons.lan_outlined,
              title: strings.setManageInstances,
              value: '${connManager.getConnections().length}',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      GatewayManagerScreen(connManager: connManager),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ActiveModelTile extends StatefulWidget {
  final SavedConnection connection;
  final ActiveProfileScope profileScope;
  const _ActiveModelTile({
    super.key,
    required this.connection,
    required this.profileScope,
  });

  @override
  State<_ActiveModelTile> createState() => _ActiveModelTileState();
}

class _ActiveModelTileState extends State<_ActiveModelTile>
    with ActiveProfileFollower<_ActiveModelTile> {
  late final DashboardClient _client;
  // null = pending or failed; empty = confirmed absence of configuration.
  String? _model;
  bool _modelLoadFailed = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _client = DashboardClient.lazy(widget.connection);
    followActiveProfile(widget.profileScope);
    _load();
  }

  @override
  void onActiveProfileChanged() {
    setState(() {
      _model = null;
      _modelLoadFailed = false;
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  /// Configuration read, not proof of the model executing a turn.
  /// Desktop 0e21933114c model-settings.tsx:281–318 starts independent
  /// info/auxiliary reads together and prefers info, including empty info.
  /// This single tile can publish valid config while the live probe is pending.
  Future<void> _load() async {
    if (!mounted) return;
    // Returning from Models can reload the same profile without changing its
    // epoch. Only the newest load owns publication from either source.
    final generation = ++_loadGeneration;
    final ticket = profileReadTicket();
    String? infoModel;
    String? auxiliaryModel;
    var infoSettled = false;
    var auxiliarySettled = false;

    void publish() {
      if (!mounted || !ticket.isCurrent || generation != _loadGeneration) {
        return;
      }
      final model = infoModel ?? auxiliaryModel;
      setState(() {
        _model = model;
        _modelLoadFailed = infoSettled && auxiliarySettled && model == null;
      });
    }

    Future<void> readInfo() async {
      try {
        final info = await _client.getModelInfo(profile: ticket.name);
        infoModel = info.model;
      } catch (_) {
        // Independent failure does not discard auxiliary configuration.
      }
      infoSettled = true;
      publish();
    }

    Future<void> readAuxiliary() async {
      try {
        final auxiliary = await _client.getAuxiliaryModels(
          profile: ticket.name,
        );
        final main = auxiliary['main'];
        if (main is Map && main['model'] is String) {
          auxiliaryModel = main['model'] as String;
        }
      } catch (_) {
        // Independent failure does not discard successful info.
      }
      auxiliarySettled = true;
      publish();
    }

    await Future.wait([readInfo(), readAuxiliary()]);
  }

  @override
  Widget build(BuildContext context) {
    return HermesNavRow(
      icon: HIcons.smart_toy_outlined,
      title: Strings.of(context).setActiveModelLabel,
      subtitle: _modelLoadFailed
          ? Strings.of(context).mdlLoadError
          : _model == ''
          ? Strings.of(context).mdlNoActiveModelTitle
          : _model,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ModelsScreen(
            connection: widget.connection,
            profileScope: widget.profileScope,
          ),
        ),
      ).then((_) => _load()),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// "Vaciar conversaciones": qué se vacía, y de verdad
// ─────────────────────────────────────────────────────────────────────────────

/// Ámbitos que el usuario puede elegir vaciar.
///
/// Antes la acción era única y SOLO limpiaba el estado local del perfil
/// (borradores, transcripciones, turnos pendientes): las sesiones seguían
/// existiendo en el servidor, así que al refrescar la lista volvían y "no se
/// borraban todas". Además no había forma de elegir entre chats normales y
/// automatizaciones (Cron), que es lo que pedía el mantenedor.
@visibleForTesting
final class HistoryCleanupSelection {
  final bool chats;
  final bool automations;

  const HistoryCleanupSelection({
    required this.chats,
    required this.automations,
  });

  static const HistoryCleanupSelection chatsOnly = HistoryCleanupSelection(
    chats: true,
    automations: false,
  );

  bool get isEmpty => !chats && !automations;

  /// Solo los chats normales son dueños del estado local del perfil
  /// (borradores/transcripciones/outbox son por perfil, no por origen): vaciar
  /// únicamente Cron NO debe arrastrarse el borrador de un chat normal.
  bool get clearsLocalProfileState => chats;

  HistoryCleanupSelection copyWith({bool? chats, bool? automations}) =>
      HistoryCleanupSelection(
        chats: chats ?? this.chats,
        automations: automations ?? this.automations,
      );
}

/// Una sesión cuenta como automatización solo por su `source` del servidor
/// ([Session.isAutomation]): el mismo campo por el que filtra la pestaña
/// "Automatización", así que la limpieza borra justo lo que esa lista enseña.
@visibleForTesting
bool isAutomationSessionRow(Session session) => session.isAutomation;

/// IDs a borrar en el servidor, hojas primero.
///
/// Un DELETE de la raíz antes que sus continuaciones convierte a la siguiente
/// hija en una sesión principal nueva que reaparece en la lista: ese era otro
/// motivo real de "no se borran todas". Se reutiliza
/// [sessionLineageDeleteOrder] y se filtra al ámbito elegido, para que elegir
/// solo Cron no arrastre un chat normal ni al contrario.
@visibleForTesting
List<String> historyCleanupDeleteOrder(
  Iterable<Session> sessions,
  HistoryCleanupSelection selection,
) {
  if (selection.isEmpty) return const <String>[];
  final all = sessions.toList(growable: false);
  final selected = all
      .where((session) => !session.isDraftOnly)
      .where(
        (session) => isAutomationSessionRow(session)
            ? selection.automations
            : selection.chats,
      )
      .toList(growable: false);
  final selectedIds = {for (final session in selected) session.id};
  final order = <String>[];
  final seen = <String>{};
  for (final session in selected) {
    final parentId = session.parentSessionId;
    if (parentId != null && parentId.isNotEmpty) continue;
    for (final id in sessionLineageDeleteOrder(session.id, all)) {
      if (selectedIds.contains(id) && seen.add(id)) order.add(id);
    }
  }
  // Una fila elegida cuyo padre ya no publica el servidor no cuelga de
  // ninguna raíz visible: se borra igualmente al final en vez de quedarse
  // para siempre.
  for (final session in selected) {
    if (seen.add(session.id)) order.add(session.id);
  }
  return order;
}

/// Resultado del borrado remoto. `rejected` son sesiones que el servidor
/// respondió OK pero no borró (las recrea un canal activo): se cuentan aparte
/// para no anunciar un éxito que no ocurrió. `skipped` son las filas que ya
/// no se intentaron porque el usuario canceló el lote a mitad.
@visibleForTesting
final class RemoteConversationClearSummary {
  final int deleted;
  final int rejected;
  final int failed;
  final int skipped;
  final bool cancelled;

  /// Of [deleted], the automation runs (Cron, tools, webhooks…). The result
  /// names them apart so the notice says what was really removed.
  final int deletedAutomations;

  const RemoteConversationClearSummary({
    required this.deleted,
    required this.rejected,
    required this.failed,
    this.skipped = 0,
    this.cancelled = false,
    this.deletedAutomations = 0,
  });

  int get deletedChats => deleted - deletedAutomations;

  static const RemoteConversationClearSummary none =
      RemoteConversationClearSummary(deleted: 0, rejected: 0, failed: 0);

  int get attempted => deleted + rejected + failed;

  /// Filas que el ámbito elegido seleccionó de verdad. `0` significa que no
  /// había NADA que borrar (no que la operación no se ejecutase): se anuncia,
  /// porque salir en silencio se leía como "no ha pasado nada".
  int get total => attempted + skipped;

  bool get allSucceeded => rejected == 0 && failed == 0 && !cancelled;
}

/// Borra en el servidor, en orden seguro, informando del avance. Cada fila se
/// aísla: un rechazo o un error de red no aborta el resto de la limpieza.
///
/// [isCancelled] se consulta ANTES de emitir cada DELETE: el borrado que ya
/// está en vuelo termina (no se puede deshacer a medias), pero no se empieza
/// ninguno nuevo. Sin este gancho un lote de 200 conversaciones era un viaje
/// sin retorno en cuanto se confirmaba el ámbito.
/// The DELETE of one row of the cleanup. A chat of that conversation whose
/// turn runs is stopped and its runtime closed first, as the chat, the
/// session list and the session detail do before theirs
/// ([ActiveChat.endRuntimeBeforeDelete]; Desktop `use-session-actions`
/// delete). When the turn cannot be stopped this throws, so the row is not
/// deleted and counts as failed.
@visibleForTesting
Future<bool> deleteSessionEndingItsChat(
  String sessionId, {
  required ActiveChatService? activeChats,
  required String connectionId,
  required String profile,
  required Future<bool> Function(String sessionId) delete,
}) async {
  await activeChats
      ?.of(connectionId, sessionId, profile: profile)
      ?.endRuntimeBeforeDelete();
  return delete(sessionId);
}

@visibleForTesting
Future<RemoteConversationClearSummary> clearRemoteConversations({
  required List<String> deleteOrder,
  required Future<bool> Function(String sessionId) deleteSession,
  void Function(int done, int total)? onProgress,
  bool Function()? isCancelled,
  bool Function(String sessionId)? isAutomation,
}) async {
  var deleted = 0;
  var deletedAutomations = 0;
  var rejected = 0;
  var failed = 0;
  var cancelled = false;
  for (var index = 0; index < deleteOrder.length; index++) {
    if (isCancelled?.call() ?? false) {
      cancelled = true;
      break;
    }
    final result = await deleteRemoteSession(
      deleteOrder[index],
      delete: deleteSession,
    );
    switch (result.status) {
      case RemoteSessionDeleteStatus.deleted:
        deleted += 1;
        if (isAutomation?.call(deleteOrder[index]) ?? false) {
          deletedAutomations += 1;
        }
      case RemoteSessionDeleteStatus.rejected:
        rejected += 1;
      case RemoteSessionDeleteStatus.failed:
        failed += 1;
    }
    onProgress?.call(index + 1, deleteOrder.length);
  }
  return RemoteConversationClearSummary(
    deleted: deleted,
    rejected: rejected,
    failed: failed,
    skipped: deleteOrder.length - (deleted + rejected + failed),
    cancelled: cancelled,
    deletedAutomations: deletedAutomations,
  );
}

/// What the cleanup would remove from the server for each scope, counted
/// from the same listing the deletion then uses. The scope dialog shows
/// these numbers, so the confirmation says exactly what goes.
@visibleForTesting
({int chats, int automations}) historyCleanupCounts(
  Iterable<Session> sessions,
) {
  final all = sessions.toList(growable: false);
  int count(HistoryCleanupSelection selection) =>
      historyCleanupDeleteOrder(all, selection).length;
  return (
    chats: count(
      const HistoryCleanupSelection(chats: true, automations: false),
    ),
    automations: count(
      const HistoryCleanupSelection(chats: false, automations: true),
    ),
  );
}

/// Elección explícita de ámbito antes de vaciar. Pública para poder blindarla
/// con widget tests sin levantar toda la pantalla de Ajustes.
@visibleForTesting
class HistoryCleanupScopeDialog extends StatefulWidget {
  const HistoryCleanupScopeDialog({
    this.initial = HistoryCleanupSelection.chatsOnly,
    this.counts,
    super.key,
  });

  final HistoryCleanupSelection initial;

  /// Server rows per scope, read before asking. Null when unknown.
  final ({int chats, int automations})? counts;

  @override
  State<HistoryCleanupScopeDialog> createState() =>
      _HistoryCleanupScopeDialogState();
}

class _HistoryCleanupScopeDialogState extends State<HistoryCleanupScopeDialog> {
  late HistoryCleanupSelection _selection = widget.initial;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final counts = widget.counts;
    return AlertDialog(
      title: Text(s.setClearConvos),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CheckboxListTile(
            key: const ValueKey('history-cleanup-scope-chats'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _selection.chats,
            title: Text(s.slFilterAll),
            subtitle: counts == null
                ? null
                : Text(
                    s.au1215CleanupChats(counts.chats),
                    key: const ValueKey('history-cleanup-count-chats'),
                    style: TextStyle(
                      fontSize: HermesType.captionSize,
                      color: colors.textSecondary,
                    ),
                  ),
            onChanged: (value) => setState(
              () => _selection = _selection.copyWith(chats: value ?? false),
            ),
          ),
          CheckboxListTile(
            key: const ValueKey('history-cleanup-scope-automations'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _selection.automations,
            title: Text(s.slFilterAutomation),
            subtitle: Text(
              counts == null
                  ? s.slFilterReports
                  : s.au1215CleanupRuns(counts.automations),
              key: const ValueKey('history-cleanup-count-automations'),
              style: TextStyle(
                fontSize: HermesType.captionSize,
                color: colors.textSecondary,
              ),
            ),
            onChanged: (value) => setState(
              () =>
                  _selection = _selection.copyWith(automations: value ?? false),
            ),
          ),
          if (counts != null) ...[
            const SizedBox(height: 8),
            Text(
              s.au1215CleanupWillDelete(
                (_selection.chats ? counts.chats : 0) +
                    (_selection.automations ? counts.automations : 0),
              ),
              key: const ValueKey('history-cleanup-will-delete'),
              style: TextStyle(
                fontSize: HermesType.supportSize,
                color: colors.textSecondary,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.commonCancel),
        ),
        TextButton(
          key: const ValueKey('history-cleanup-scope-confirm'),
          onPressed: _selection.isEmpty
              ? null
              : () => Navigator.pop(context, _selection),
          child: Text(s.commonDelete, style: TextStyle(color: colors.error)),
        ),
      ],
    );
  }
}

@visibleForTesting
class HistoryCleanupSection extends StatefulWidget {
  final SavedConnection connection;
  final ConnectionManager connManager;
  final Future<bool> Function()? verifyHistoryCleanupForTesting;

  /// Cliente del Gateway con el que se borran las sesiones del servidor. Solo
  /// se inyecta en tests; en producción se construye (y se cierra) por cada
  /// limpieza a partir de la instancia activa.
  final ApiClient? remoteClientOverride;

  /// The open chats, whose running turns are stopped before their DELETE.
  /// Only tests inject it; otherwise it is the app's.
  final ActiveChatService? activeChatsOverride;

  const HistoryCleanupSection({
    required this.connection,
    required this.connManager,
    this.verifyHistoryCleanupForTesting,
    @visibleForTesting this.remoteClientOverride,
    @visibleForTesting this.activeChatsOverride,
    super.key,
  });

  @override
  State<HistoryCleanupSection> createState() => _HistoryCleanupSectionState();
}

class _HistoryCleanupSectionState extends State<HistoryCleanupSection> {
  bool _clearingNormal = false;
  // Avance del borrado remoto (filas borradas / total): el usuario veía solo
  // un spinner sin saber si estaba pasando algo.
  int _remoteDone = 0;
  int _remoteTotal = 0;
  // Cancelación pedida por el usuario sobre el lote en curso.
  bool _cancelRequested = false;

  /// Aviso de que la limpieza terminó SIN hacer nada y por qué.
  ///
  /// Varias salidas anticipadas (instancia cambiada, ámbito sin filas)
  /// devolvían sin decir absolutamente nada: el mantenedor tocaba "vaciar",
  /// no pasaba nada y no había explicación posible en pantalla.
  void _showCleanupNotice(String message) {
    if (!mounted) return;
    AppFeedback.notify(
      context,
      FeedbackKind.error,
      message,
      warning: true,
      duration: const Duration(seconds: 5),
    );
  }

  String _summaryMessage(
    Strings s,
    LocalConversationClearSummary? result,
    RemoteConversationClearSummary remote,
  ) {
    final parts = <String>[];
    if (remote.cancelled) {
      // Cancelado a mitad: lo primero que hay que decir es cuántas se
      // borraron ya y cuántas se han quedado donde estaban.
      parts.add(s.chaStatusCancelled);
      parts.add(
        s.crnCleanupPartial(
          remote.deleted,
          remote.skipped + remote.rejected + remote.failed,
        ),
      );
    } else if (remote.total == 0) {
      // Cero filas en el ámbito elegido. Antes esto se anunciaba como
      // "0 conversaciones borradas" (o se tapaba con el recuento local) y se
      // leía como un fallo mudo.
      parts.add(s.slEmptyFilter);
    } else {
      if (remote.deletedChats > 0) {
        parts.add(s.setConvosCleared(remote.deletedChats));
      }
      if (remote.deletedAutomations > 0) {
        parts.add(s.au1215CleanupRunsDeleted(remote.deletedAutomations));
      }
      if (remote.rejected > 0 || remote.failed > 0) {
        parts.add(
          s.crnCleanupPartial(remote.deleted, remote.rejected + remote.failed),
        );
      }
    }
    if (result != null) {
      if (result.transcripts.removed > 0) {
        parts.add(s.setLocalConvosCleared(result.transcripts.removed));
      }
      parts.add(s.setDraftsCleared(result.drafts.removed));
      if (result.outbox.removed > 0) {
        parts.add(s.setPendingTurnsCleared(result.outbox.removed));
      }
      if (result.localFailureCount > 0) {
        parts.add(s.setLocalClearFailures(result.localFailureCount));
      }
    }
    if (parts.isEmpty) parts.add(s.setConvosCleared(0));
    return parts.join(' · ');
  }

  Future<bool> Function() _captureHistoryCleanupVerifier() {
    final override = widget.verifyHistoryCleanupForTesting;
    if (override != null) return override;
    final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
    final reason = Strings.of(context).setVerifyToClear;
    return () => lock == null
        ? Future<bool>.value(true)
        : LockScreen.verify(context, lock, reason: reason);
  }

  Future<bool> _authorizeHistoryCleanup({
    required SavedConnection targetConnection,
    required Future<bool> Function() verifier,
  }) async {
    final allowed = await authorizeHistoryCleanup(
      readOnly: targetConnection.readOnly,
      verifyAppLock: verifier,
    );
    if (!mounted) return false;
    // La instancia activa cambió mientras se pedía App Lock: no se toca la
    // instancia nueva, pero se DICE, en vez de no hacer nada en silencio.
    if (widget.connection.id != targetConnection.id) {
      _showCleanupNotice(_connectionLostMessage());
      return false;
    }
    if (!allowed && targetConnection.readOnly) {
      showReadOnlyNotice(context);
    }
    return allowed;
  }

  /// "No se pudo vaciar: sin conexión con el gateway". Cubre las dos formas
  /// reales de perder el destino a mitad de la operación: cambiar de instancia
  /// activa y quedarse sin el gateway con el que se empezó.
  String _connectionLostMessage() {
    final s = Strings.of(context);
    return s.setClearError(s.slNoGateway);
  }

  /// Corta el lote en curso. El DELETE en vuelo termina; los siguientes no se
  /// emiten y el resumen cuenta solo lo que se borró de verdad.
  void _requestCancelNormal() {
    if (!_clearingNormal || _cancelRequested) return;
    setState(() => _cancelRequested = true);
  }

  /// Borra en el SERVIDOR las conversaciones del ámbito elegido, tomadas del
  /// mismo listado [sessions] cuyo recuento mostró la confirmación.
  ///
  /// Esta es la mitad que faltaba: la acción solo limpiaba el estado local del
  /// perfil, así que las sesiones seguían en el servidor y volvían a aparecer
  /// en la lista al refrescar ("no se suelen eliminar todas").
  Future<RemoteConversationClearSummary> _clearRemote({
    required ApiClient client,
    required List<Session> sessions,
    required String targetProfile,
    required HistoryCleanupSelection selection,
  }) async {
    final order = historyCleanupDeleteOrder(sessions, selection);
    if (order.isEmpty) return RemoteConversationClearSummary.none;
    final automationIds = {
      for (final session in sessions)
        if (isAutomationSessionRow(session)) session.id,
    };
    if (mounted) {
      setState(() {
        _remoteDone = 0;
        _remoteTotal = order.length;
      });
    }
    final activeChats =
        widget.activeChatsOverride ??
        context.findAncestorStateOfType<HermesAppState>()?.activeChats;
    final connectionId = widget.connection.id;
    return await clearRemoteConversations(
      deleteOrder: order,
      deleteSession: (sessionId) => deleteSessionEndingItsChat(
        sessionId,
        activeChats: activeChats,
        connectionId: connectionId,
        profile: targetProfile,
        delete: (id) => client.deleteSession(id, profile: targetProfile),
      ),
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _remoteDone = done;
          _remoteTotal = total;
        });
      },
      // Cancelar desde la propia fila: mientras el lote avanza, el botón
      // de la fila levanta esta bandera y el bucle deja de emitir DELETEs.
      isCancelled: () => _cancelRequested || !mounted,
      isAutomation: automationIds.contains,
    );
  }

  Future<void> _clearNormal() async {
    if (_clearingNormal) return;
    final targetConnection = widget.connection;
    final targetProfile = Session.profileOwner(
      widget.connManager.activeProfileFor(targetConnection.id),
    );
    final verifier = _captureHistoryCleanupVerifier();
    setState(() {
      _clearingNormal = true;
      _cancelRequested = false;
    });
    final override = widget.remoteClientOverride;
    final client = override ?? ApiClient.forConnection(targetConnection);

    try {
      if (!await _authorizeHistoryCleanup(
        targetConnection: targetConnection,
        verifier: verifier,
      )) {
        return;
      }
      if (!mounted) return;
      // The server rows are listed BEFORE asking, and that same listing is
      // what gets deleted: the dialog states exactly how many conversations
      // and automation runs go, and the result counts the same rows. The
      // Dashboard folds continuations into their parent and deletes the
      // whole chain with it.
      final sessions = await client.getSessions(profile: targetProfile);
      if (!mounted) return;
      if (widget.connection.id != targetConnection.id) {
        _showCleanupNotice(_connectionLostMessage());
        return;
      }
      // Elección explícita de ámbito: chats normales, automatizaciones (Cron)
      // o ambos. Antes la acción era única y Cron quedaba siempre fuera.
      final counts = historyCleanupCounts(sessions);
      final selection = await showHermesDialogRoute<HistoryCleanupSelection>(
        context: context,
        builder: (_) => HistoryCleanupScopeDialog(counts: counts),
      );
      if (!mounted) return;
      // Cancelar en el diálogo (o no elegir ámbito) es una decisión del
      // usuario: se sale sin ruido. Perder la instancia destino NO lo es.
      if (selection == null || selection.isEmpty) return;
      if (widget.connection.id != targetConnection.id) {
        _showCleanupNotice(_connectionLostMessage());
        return;
      }

      final remote = await _clearRemote(
        client: client,
        sessions: sessions,
        targetProfile: targetProfile,
        selection: selection,
      );
      if (!mounted) return;
      // La instancia activa cambió DESPUÉS de haber borrado en el servidor:
      // antes se salía aquí en silencio, sin invalidar la lista y sin decir
      // cuántas se habían borrado ya. Ese es el "no se eliminaron, no sé qué
      // ocurre": el borrado sí había pasado, pero nadie lo contaba. Ahora se
      // informa y se invalida igual, y solo se omite la parte local (que
      // pertenece al perfil de la instancia que ya no está en pantalla).
      final connectionChanged = widget.connection.id != targetConnection.id;
      if (connectionChanged) {
        if (remote.deleted > 0) {
          historyCleanupInvalidations.publish(
            connectionId: targetConnection.id,
            scope: HistoryCleanupScope.normalConversations,
          );
        }
        final s = Strings.of(context);
        _showCleanupNotice(
          '${_connectionLostMessage()} · ${s.setConvosCleared(remote.deleted)}',
        );
        return;
      }

      // cs1215: the encrypted cold-start tails and the remembered route of
      // this profile may name chats just deleted; a cache is never worth
      // keeping over a cleanup the user asked for.
      if (remote.deleted > 0 || selection.clearsLocalProfileState) {
        await context
            .findAncestorStateOfType<HermesAppState>()
            ?.activeChats
            .forgetColdStartProfile(targetConnection.id, targetProfile);
        if (!mounted) return;
      }
      LocalConversationClearSummary? result;
      // Cancelado a mitad: NO se arrastra además el estado local del perfil.
      // Pedir parar tiene que parar todo lo que no se haya hecho ya.
      if (selection.clearsLocalProfileState && !remote.cancelled) {
        result = await clearProfileLocalConversationState(
          connectionId: targetConnection.id,
          profile: targetProfile,
          clearDrafts: ({required String profile}) async {
            final prefs = await SharedPreferences.getInstance();
            return ChatDraftStore(
              prefs,
            ).deleteForProfile(targetConnection.id, profile);
          },
          clearTranscripts: ({required String profile}) =>
              LocalTranscriptStore.deleteForProfile(
                targetConnection.id,
                profile,
              ),
          clearOutbox: ({required String profile}) =>
              TurnOutboxStore().deleteForProfile(targetConnection.id, profile),
          clearGlobalActivity:
              ({required String connectionId, required String profile}) async {
                final aggregate = context
                    .findAncestorStateOfType<HermesAppState>()
                    ?.activeChats
                    .globalActivity;
                aggregate?.clearProfile(connectionId, profile);
                await aggregate?.flushJournal();
              },
        );
      }
      if (!mounted) return;
      if ((result?.hasChanges ?? false) || remote.deleted > 0) {
        historyCleanupInvalidations.publish(
          connectionId: targetConnection.id,
          scope: HistoryCleanupScope.normalConversations,
        );
      }
      final allSucceeded =
          (result?.allSucceeded ?? true) && remote.allSucceeded;
      AppFeedback.notify(
        context,
        allSucceeded && remote.total > 0
            ? FeedbackKind.routine
            : FeedbackKind.critical,
        _summaryMessage(Strings.of(context), result, remote),
        warning: !allSucceeded,
        duration: const Duration(seconds: 5),
      );
    } catch (e) {
      // Las fuentes locales se aíslan dentro del coordinador; este fallback
      // cubre el listado/borrado remoto y los fallos al preparar la operación.
      if (!mounted) return;
      final s = Strings.of(context);
      AppFeedback.of(
        context,
      ).notify(FeedbackKind.error, s.setClearError(localizedApiError(s, e)));
    } finally {
      if (override == null) client.close();
      if (mounted) {
        setState(() {
          _clearingNormal = false;
          _cancelRequested = false;
          _remoteDone = 0;
          _remoteTotal = 0;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return HistoryCleanupActionList(
      readOnly: widget.connection.readOnly,
      clearingNormal: _clearingNormal,
      onClearNormal: _clearNormal,
      remoteProgress: _remoteTotal == 0
          ? null
          : (done: _remoteDone, total: _remoteTotal),
      // Solo se ofrece cancelar cuando hay un lote remoto en vuelo y todavía
      // queda algo por emitir. Tras pedirlo, el botón desaparece (el DELETE en
      // curso ya no se puede parar) y vuelve el spinner.
      onCancelNormal: _clearingNormal && _remoteTotal > 0 && !_cancelRequested
          ? _requestCancelNormal
          : null,
    );
  }
}

@visibleForTesting
class HistoryCleanupActionList extends StatelessWidget {
  final bool readOnly;
  final bool clearingNormal;
  final VoidCallback onClearNormal;

  /// Filas borradas / total mientras la limpieza remota está en curso. Null
  /// cuando no hay borrado remoto en marcha.
  final ({int done, int total})? remoteProgress;

  /// Corta el lote en curso. Null cuando no hay nada que cancelar.
  final VoidCallback? onCancelNormal;

  const HistoryCleanupActionList({
    required this.readOnly,
    required this.clearingNormal,
    required this.onClearNormal,
    this.remoteProgress,
    this.onCancelNormal,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return HermesGroup(
      children: [
        _HistoryCleanupActionRow(
          actionKey: const ValueKey('history-cleanup-normal'),
          icon: HIcons.forum_outlined,
          title: s.setClearConvos,
          // La acción ahora PREGUNTA qué vaciar: el subtítulo anuncia la
          // elección en vez de prometer que Cron se conserva siempre.
          subtitle: '${s.slFilterAll} · ${s.slFilterAutomation}',
          busy: clearingNormal,
          progress: remoteProgress,
          onCancel: onCancelNormal,
          onTap: readOnly || clearingNormal ? null : onClearNormal,
        ),
      ],
    );
  }
}

class _HistoryCleanupActionRow extends StatelessWidget {
  final Key actionKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool busy;
  final VoidCallback? onTap;

  /// Avance determinista de una operación por lotes (filas hechas / total).
  final ({int done, int total})? progress;

  /// Corta el lote en curso. Solo se pinta mientras [progress] está activo:
  /// es el único momento en el que queda algo por emitir que se pueda parar.
  final VoidCallback? onCancel;
  // true (por defecto) conserva el tinte error de las acciones de borrado de
  // historial; false lo usa como fila de mantenimiento neutra (p. ej.
  // limpiar datos huérfanos), sin sonar tan alarmante como "eliminar".
  final bool destructive;

  const _HistoryCleanupActionRow({
    required this.actionKey,
    required this.icon,
    required this.title,
    required this.busy,
    required this.onTap,
    this.subtitle,
    this.progress,
    this.onCancel,
    this.destructive = true,
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final foreground = onTap == null
        ? colors.textDisabled
        : (destructive ? colors.error : colors.textPrimary);
    final showProgress = progress != null && progress!.total > 0;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: actionKey,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpace.x4,
              vertical: 11,
            ),
            // El avance NO va dentro de la columna de texto: creciendo ahí
            // hacía que el `Row` (alineado al centro) recolocara el icono de
            // la izquierda y el spinner de la derecha respecto al título, y la
            // fila se veía descuadrada frente a sus vecinas del grupo.
            // Aquí la fila icono/título/trailing conserva EXACTAMENTE su
            // geometría de reposo y el avance se añade como una banda debajo.
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // La banda de avance se suma a la altura del grupo, así que
                // la fila icono/título necesita su propio alto mínimo (64 del
                // `ConstrainedBox` menos los 11+11 de padding): sin él el
                // bloque de texto se recolocaba unos píxeles al aparecer y
                // desaparecer la banda.
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 42),
                  child: Row(
                    children: [
                      Icon(icon, size: 21, color: foreground),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                color: foreground,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (subtitle != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                subtitle!,
                                style: TextStyle(
                                  color: onTap == null
                                      ? colors.textDisabled
                                      : colors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      // El trailing mantiene su ancho en los tres estados
                      // (chevron 19 / spinner 20): cancelar vive en la banda
                      // de avance, así el texto no se reflowea al arrancar.
                      if (busy)
                        const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        Icon(HIcons.chevron_right, size: 19, color: foreground),
                    ],
                  ),
                ),
                // Crecer de golpe y encogerse de golpe al terminar era la otra
                // mitad del descuadre: la sección entera saltaba.
                AnimatedSize(
                  duration: Motion.duration(context, Motion.base),
                  curve: Motion.size,
                  alignment: Alignment.topCenter,
                  child: !showProgress
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Row(
                            children: [
                              // Barra real de avance: un spinner no dice si un
                              // lote de 200 va por la 3 o por la 190.
                              Expanded(
                                child: ClipRRect(
                                  key: const ValueKey(
                                    'history-cleanup-progress',
                                  ),
                                  borderRadius: BorderRadius.circular(3),
                                  child: LinearProgressIndicator(
                                    minHeight: 4,
                                    value: progress!.done / progress!.total,
                                    backgroundColor: colors.divider,
                                    color: colors.accent,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '${progress!.done}/${progress!.total}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.textSecondary,
                                ),
                              ),
                              if (onCancel != null)
                                IconButton(
                                  key: const ValueKey('history-cleanup-cancel'),
                                  icon: Icon(
                                    HIcons.close,
                                    size: 16,
                                    color: colors.textSecondary,
                                  ),
                                  // Objetivo táctil real de 44dp aunque el
                                  // icono visible sea de 16dp.
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 44,
                                    minHeight: 44,
                                  ),
                                  tooltip: s.commonCancel,
                                  onPressed: onCancel,
                                )
                              else
                                // El hueco del botón se reserva igual: al
                                // aceptarse la cancelación la banda no puede
                                // encogerse de golpe.
                                const SizedBox.square(dimension: 44),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OrphanDataTile extends StatefulWidget {
  final ConnectionManager connManager;
  const _OrphanDataTile({required this.connManager});

  @override
  State<_OrphanDataTile> createState() => _OrphanDataTileState();
}

class _OrphanDataTileState extends State<_OrphanDataTile> {
  bool _cleaning = false;

  Future<void> _clean() async {
    setState(() => _cleaning = true);
    try {
      final removed = await widget.connManager.pruneOrphanData();
      if (!mounted) return;
      final s = Strings.of(context);
      AppFeedback.of(context).notify(
        FeedbackKind.routine,
        removed == 0 ? s.secNoOrphans : s.secOrphansRemoved(removed),
      );
    } catch (e) {
      if (!mounted) return;
      AppFeedback.of(context).notify(
        FeedbackKind.error,
        Strings.of(context).secCleanFailed(e.toString()),
      );
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Fila compacta coherente con el resto de la pantalla en vez de un
    // ListTile genérico: reutiliza _HistoryCleanupActionRow.
    return HermesGroup(
      children: [
        _HistoryCleanupActionRow(
          actionKey: const ValueKey('orphan-data-clean'),
          icon: HIcons.cleaning_services_outlined,
          title: Strings.of(context).secOrphanTitle,
          subtitle: Strings.of(context).secOrphanSubtitle,
          busy: _cleaning,
          onTap: _cleaning ? null : _clean,
          destructive: false,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// "Actualizar Hermes": progreso real y confirmación honesta
// ─────────────────────────────────────────────────────────────────────────────

/// Fases observables de una actualización de Hermes.
@visibleForTesting
enum HermesUpdateStep {
  /// POST /api/hermes/update en vuelo.
  requesting,

  /// El servidor aceptó la orden y está ejecutando `hermes update`.
  applying,

  /// El gateway dejó de responder: se está reiniciando.
  restarting,

  /// El gateway volvió; se comprueba si la versión nueva está viva.
  verifying,

  /// Versión nueva confirmada.
  done,

  /// El servidor recibió la orden pero la app no pudo probar la versión nueva.
  unverified,
}

/// Ventana durante la que se insiste en PROBAR que la versión cambió antes de
/// conformarse con "el POST devolvió 2xx".
@visibleForTesting
const Duration hermesUpdateVerifyGrace = Duration(seconds: 45);

/// Estado del indicador de progreso de la actualización.
@visibleForTesting
final class HermesUpdateProgress {
  final HermesUpdateStep step;
  final int elapsedSeconds;

  /// Latest useful line of the server's update log, shown while running.
  final String? detail;

  const HermesUpdateProgress({
    required this.step,
    this.elapsedSeconds = 0,
    this.detail,
  });

  /// Pasos que se pintan como recorrido (los terminales no añaden un paso).
  static const List<HermesUpdateStep> track = <HermesUpdateStep>[
    HermesUpdateStep.requesting,
    HermesUpdateStep.applying,
    HermesUpdateStep.restarting,
    HermesUpdateStep.verifying,
  ];

  int get totalSteps => track.length;

  int get stepNumber => switch (step) {
    HermesUpdateStep.requesting => 1,
    HermesUpdateStep.applying => 2,
    HermesUpdateStep.restarting => 3,
    HermesUpdateStep.verifying => 4,
    HermesUpdateStep.done || HermesUpdateStep.unverified => track.length,
  };

  double get fraction => stepNumber / totalSteps;

  bool get finished =>
      step == HermesUpdateStep.done || step == HermesUpdateStep.unverified;

  /// Etiqueta del paso. Reutiliza los textos ya traducidos del flujo de
  /// actualización/reinicio para no inventar copy sin traducir.
  String label(Strings s) => switch (step) {
    HermesUpdateStep.requesting => s.setUpdateHermes,
    HermesUpdateStep.applying => s.setUpdateStarted,
    HermesUpdateStep.restarting => s.setGatewayRestarting,
    HermesUpdateStep.verifying => s.setCheckingStatus,
    HermesUpdateStep.done => s.setHermesUpdated,
    HermesUpdateStep.unverified => s.setUpdateUnconfirmed,
  };
}

/// Veredicto de una pasada de sondeo tras pedir la actualización.
@visibleForTesting
enum HermesUpdateVerdict { keepWaiting, confirmed, unverified }

/// Decide si una lectura de `/api/status` PRUEBA que la actualización se
/// aplicó.
///
/// Bug que arregla: bastaba con que el POST devolviese 2xx
/// (`responseConfirmed`) para que la PRIMERA lectura del estado —a los 3 s,
/// con el gateway todavía en la versión anterior— se diese por buena. La app
/// anunciaba "Hermes actualizado a vX" con la versión VIEJA y, al saltarse por
/// completo el `checkUpdate` de verificación, una actualización que no se
/// había aplicado quedaba como un éxito. Ahora la confirmación exige
/// evidencia: la versión cambió, o el propio servidor dice que ya no hay
/// actualización pendiente.
@visibleForTesting
HermesUpdateVerdict classifyHermesUpdatePoll({
  required bool gatewayRunning,
  required String previousVersion,
  required String observedVersion,
  required bool? updateStillAvailable,
  required bool responseConfirmed,
  required Duration elapsed,
  Duration graceWindow = hermesUpdateVerifyGrace,
}) {
  if (!gatewayRunning) return HermesUpdateVerdict.keepWaiting;
  final versionChanged =
      previousVersion.isNotEmpty &&
      observedVersion.isNotEmpty &&
      observedVersion != previousVersion;
  if (versionChanged || updateStillAvailable == false) {
    return HermesUpdateVerdict.confirmed;
  }
  // Sin evidencia: si el servidor confirmó la orden no tiene sentido esperar
  // los 3 minutos completos, pero tampoco se anuncia como aplicada.
  if (responseConfirmed && elapsed >= graceWindow) {
    return HermesUpdateVerdict.unverified;
  }
  return HermesUpdateVerdict.keepWaiting;
}

/// What the user is told when an update ends.
@visibleForTesting
String hermesUpdateResultMessage(Strings s, HermesUpdateResult result) {
  switch (result.outcome) {
    case HermesUpdateOutcome.failed:
      final detail = result.issue == HermesUpdateIssue.serverNoReturn
          ? s.setUpdateServerNoReturn
          : result.detail;
      return s.setUpdateError(
        detail == null || detail.isEmpty ? s.setUpdateFailedNoDetail : detail,
      );
    case HermesUpdateOutcome.partial:
      return result.issue == HermesUpdateIssue.gatewayNotConfirmed
          ? s.setUpdateGatewayNotConfirmed
          : s.setUpdatePartial;
    case HermesUpdateOutcome.unverified:
      return s.setUpdateUnconfirmed;
    case HermesUpdateOutcome.confirmed:
      final version = (result.version ?? '').trim();
      return version.isEmpty
          ? s.setHermesUpdated
          : s.setHermesUpdatedTo(version);
  }
}

/// Indicador de progreso real (barra + paso n/N), no un spinner: el usuario
/// no tenía forma de saber si "Actualizar Hermes" estaba haciendo algo.
@visibleForTesting
class HermesUpdateProgressPanel extends StatelessWidget {
  const HermesUpdateProgressPanel({required this.progress, super.key});

  final HermesUpdateProgress progress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    final s = Strings.of(context);
    final tone = switch (progress.step) {
      HermesUpdateStep.done => colors.success,
      HermesUpdateStep.unverified => colors.warning,
      _ => colors.accent,
    };
    return HermesPanel(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.x4,
          vertical: 14,
        ),
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    progress.step == HermesUpdateStep.done
                        ? HIcons.check_circle_outline
                        : progress.step == HermesUpdateStep.unverified
                        ? HIcons.help_outline_rounded
                        : HIcons.system_update_alt,
                    size: 18,
                    color: tone,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      progress.label(s),
                      style: TextStyle(
                        fontSize: HermesType.valueSize,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '${progress.stepNumber}/${progress.totalSteps}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                key: const ValueKey('hermes-update-progress-bar'),
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  minHeight: 5,
                  value: progress.fraction,
                  backgroundColor: colors.divider,
                  color: tone,
                ),
              ),
              if (!progress.finished) ...[
                if (progress.detail case final detail?) ...[
                  const SizedBox(height: 6),
                  Text(
                    detail,
                    key: const ValueKey('hermes-update-progress-detail'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: colors.textSecondary),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  '${progress.elapsedSeconds}s',
                  style: TextStyle(fontSize: 11, color: colors.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Tarjeta de actualización de Hermes (hermes update vía Dashboard API).
/// Muestra versión actual y, si hay update, permite aplicarla con doble
/// Sección de mantenimiento del servidor: diagnóstico (estado real vía
/// /api/status), actualización de Hermes (un único flujo claro) y reinicio
/// del gateway como acción separada. Lectura segura; las acciones mutantes
/// (actualizar / reiniciar) piden confirmación explícita + App Lock.
class _MaintenanceSection extends StatefulWidget {
  final SavedConnection connection;
  final ConnectionManager connManager;
  const _MaintenanceSection({
    super.key,
    required this.connection,
    required this.connManager,
  });

  @override
  State<_MaintenanceSection> createState() => _MaintenanceSectionState();
}

class _MaintenanceSectionState extends State<_MaintenanceSection> {
  late SavedConnection _connection;
  late DashboardClient _client;
  bool _loading = true;
  bool _busy = false; // actualizar o reiniciar en curso
  String? _error;
  Map<String, dynamic>? _status; // /api/status
  Map<String, dynamic>? _update; // /api/hermes/update/check
  HermesUpdatePresentation? _updateFailure;
  // The update check runs beside the server status, never in front of it.
  bool _updateChecking = true;
  int _refreshGeneration = 0;
  int _updateGeneration = 0;
  Timer? _updateCap;
  bool _hermesAutoUpdate = false; // toggle de auto-actualización de Hermes
  bool _waitingGateway = false; // esperando que el gateway vuelva tras reinicio
  HermesUpdateProgress? _updateProgress; // progreso real de "Actualizar Hermes"

  bool _requiresDashboardAccess(Object error) {
    if (error is DashboardHttpException) {
      return error.statusCode == 401 || error.statusCode == 403;
    }
    if (error is! DashboardAuthException) return false;
    return error.code != DashboardAuthFailureCode.rateLimited &&
        error.code != DashboardAuthFailureCode.loginFailed;
  }

  @override
  void initState() {
    super.initState();
    _connection = widget.connection;
    _client = DashboardClient.lazy(_connection);
    HermesUpdatePreferences.enabled().then((v) {
      if (mounted) setState(() => _hermesAutoUpdate = v);
    });
    _refresh();
    // Actualización lanzada antes de salir de Ajustes y aún sin resultado:
    // se retoma su progreso en vez de ofrecer lanzar otra.
    final pending = HermesUpdateSession.of(_connection.id);
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_presentHermesUpdate(pending));
      });
    } else {
      unawaited(_resumePersistedUpdate());
    }
  }

  /// An update persisted before Android killed the app resumes here too, so
  /// Settings shows its progress instead of offering another one.
  Future<void> _resumePersistedUpdate() async {
    final session = await HermesUpdateSession.resumePersisted(_connection.id);
    if (session == null) return;
    // Tracked even if this screen is gone: the session releases itself.
    unawaited(session.track(hermesUpdateProbesFor(_connection, session)));
    if (mounted) unawaited(_presentHermesUpdate(session));
  }

  @override
  void dispose() {
    _updateCap?.cancel();
    _client.close();
    super.dispose();
  }

  /// Lee `/api/status` (PÚBLICO) directo, sin pasar por la sesión del Dashboard.
  /// Devuelve null si no responde. Permite ver el estado del servidor aunque el
  /// Dashboard tenga su propio login.
  Future<Map<String, dynamic>?> _publicServerStatus() async {
    try {
      if (_connection.sshGateway) return await _client.getServerStatus();
      final base = _connection.effectiveDashboardUrl.replaceAll(
        RegExp(r'/+$'),
        '',
      );
      final res = await http
          .get(Uri.parse(TransportPrivacy.requireAllowed('$base/api/status')))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body);
      return data is Map<String, dynamic> ? data : null;
    } catch (e) {
      debugPrint('[settings] status unavailable (${e.runtimeType})');
      return null;
    }
  }

  Future<void> _refresh({bool forceUpdate = false}) async {
    final generation = ++_refreshGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    // Both reads start now. The panel paints on the status; the update row
    // keeps its own state (Desktop: `checkHermesUpdate` is independent).
    unawaited(_checkUpdate(force: forceUpdate));
    try {
      Map<String, dynamic> status;
      try {
        status = await _client.getServerStatus();
      } catch (e) {
        // `getServerStatus` pasa por la sesión del Dashboard (que puede tener su
        // propio login). Pero `/api/status` es PÚBLICO: lo leemos directo para
        // ver el estado (versión, gateway, si hay update) aunque el login del
        // dashboard no esté disponible.
        final pub = await _publicServerStatus();
        if (pub == null) rethrow;
        status = pub;
      }
      if (!mounted || generation != _refreshGeneration) return;
      setState(() {
        _status = status;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _refreshGeneration) return;
      final s = e.toString();
      setState(() {
        _error = s.contains('401')
            ? Strings.of(context).setDashTokenNote
            : s.contains('SocketException') || s.contains('timed out')
            ? Strings.of(context).setServerUnreachable
            : Strings.of(context).setStatusCheckError;
        _loading = false;
      });
    }
  }

  /// Visible cap for the update row: past it the row reads "unavailable" with
  /// a retry, but an answer of the same generation may still replace it.
  static const _updateVisibleCap = Duration(seconds: 6);

  Future<void> _checkUpdate({required bool force}) async {
    final generation = ++_updateGeneration;
    _updateCap?.cancel();
    setState(() {
      _updateChecking = true;
      _update = null;
      _updateFailure = null;
    });
    _updateCap = Timer(_updateVisibleCap, () {
      if (!mounted || generation != _updateGeneration || !_updateChecking) {
        return;
      }
      setState(() {
        _updateChecking = false;
        _updateFailure = HermesUpdatePresentation.checkFailed(
          fallbackVersion: (_status?['version'] ?? '—').toString(),
        );
      });
    });
    Map<String, dynamic>? update;
    HermesUpdatePresentation? failure;
    try {
      update = await _client.checkUpdate(force: force);
    } catch (e) {
      debugPrint('[settings] no se pudo comprobar actualización de Hermes: $e');
      final fallbackVersion = (_status?['version'] ?? '—').toString();
      if (_requiresDashboardAccess(e)) {
        failure = HermesUpdatePresentation.dashboardAccessRequired(
          fallbackVersion: fallbackVersion,
        );
      } else if (e is! DashboardHttpException || e.statusCode != 404) {
        failure = HermesUpdatePresentation.checkFailed(
          fallbackVersion: fallbackVersion,
        );
      }
    }
    if (!mounted || generation != _updateGeneration) return;
    _updateCap?.cancel();
    setState(() {
      _update = update;
      _updateFailure = failure;
      _updateChecking = false;
    });
    // Only a confirmed `update_available == true` can start the auto-update.
    if (update != null) _maybeAutoUpdateHermes();
  }

  Future<void> _configureDashboardAccess() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => InstanceEditScreen(
          connManager: widget.connManager,
          initial: _connection,
        ),
      ),
    );
    if (!mounted) return;

    SavedConnection? refreshed;
    for (final connection in widget.connManager.getConnections()) {
      if (connection.id == _connection.id) {
        refreshed = connection;
        break;
      }
    }
    if (refreshed != null) _connection = refreshed;
    _client.close();
    _client = DashboardClient.lazy(_connection);
    await _refresh(forceUpdate: true);
  }

  Future<bool> _confirmLock(String reason) async {
    final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
    if (lock != null && lock.enabled) {
      final ok = await LockScreen.verify(context, lock, reason: reason);
      if (!ok) return false;
    }
    return true;
  }

  /// Tras una actualización/reinicio, el gateway se cae unos segundos. En vez de
  /// un delay fijo (que dejaba la app pillada), sondeamos `/api/status` (público)
  /// con reintentos hasta que vuelva a estar "running", mostrando un estado
  /// "reiniciando". Así el corte no se nota y la app se recupera sola.
  ///
  /// Con [waitForUpdate] la vuelta del gateway NO basta: hay que probar que la
  /// versión nueva está viva (ver [classifyHermesUpdatePoll]). Cada pasada
  /// publica además el paso actual en [_updateProgress].
  Future<bool> _waitForGatewayBack({
    Duration timeout = const Duration(minutes: 3),
    bool waitForUpdate = false,
    bool updateResponseConfirmed = false,
    String previousVersion = '',
  }) async {
    if (mounted) setState(() => _waitingGateway = true);
    final started = DateTime.now();
    final deadline = started.add(timeout);
    var confirmed = false;
    try {
      while (mounted && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(seconds: 3));
        if (!mounted) break;
        Map<String, dynamic>? status;
        try {
          status = await _publicServerStatus();
        } catch (_) {
          // gateway aún reiniciando: seguimos esperando sin romper.
          status = null;
        }
        final running =
            status != null &&
            (status['gateway_running'] == true ||
                status['gateway_state'] == 'running');
        if (!running) {
          if (waitForUpdate) {
            _publishUpdateStep(HermesUpdateStep.restarting, started);
          }
          continue;
        }
        if (!waitForUpdate) {
          confirmed = true;
          if (mounted) setState(() => _status = status);
          break;
        }
        _publishUpdateStep(HermesUpdateStep.verifying, started);
        final observedVersion = (status['version'] ?? '').toString().trim();
        final versionChanged =
            previousVersion.isNotEmpty &&
            observedVersion.isNotEmpty &&
            observedVersion != previousVersion;
        // Se verifica SIEMPRE que no haya cambio de versión, también cuando el
        // POST devolvió 2xx: ese atajo era justo lo que dejaba pasar una
        // actualización no aplicada como un éxito.
        bool? updateStillAvailable;
        if (!versionChanged) {
          try {
            final check = await _client.checkUpdate(force: true);
            final available = check['update_available'];
            updateStillAvailable = available is bool ? available : null;
          } catch (_) {
            // El Dashboard puede estar rotando su sesión durante el reinicio:
            // sin dato, se sigue esperando en vez de afirmar nada.
            updateStillAvailable = null;
          }
        }
        final verdict = classifyHermesUpdatePoll(
          gatewayRunning: true,
          previousVersion: previousVersion,
          observedVersion: observedVersion,
          updateStillAvailable: updateStillAvailable,
          responseConfirmed: updateResponseConfirmed,
          elapsed: DateTime.now().difference(started),
        );
        if (verdict == HermesUpdateVerdict.confirmed) {
          confirmed = true;
          if (mounted) setState(() => _status = status);
          break;
        }
        if (verdict == HermesUpdateVerdict.unverified) break;
      }
    } finally {
      if (mounted) setState(() => _waitingGateway = false);
      if (mounted) await _refresh(forceUpdate: waitForUpdate);
    }
    return confirmed;
  }

  void _publishUpdateStep(HermesUpdateStep step, DateTime started) {
    if (!mounted) return;
    setState(() {
      _updateProgress = HermesUpdateProgress(
        step: step,
        elapsedSeconds: DateTime.now().difference(started).inSeconds,
      );
    });
  }

  bool _hermesAutoTriggered = false;

  /// Si el toggle de auto-actualización de Hermes está activo y hay una versión
  /// nueva, la aplica automáticamente (una vez por carga de pantalla). No aplica
  /// al agente local.
  Future<void> _maybeAutoUpdateHermes() async {
    if (_hermesAutoTriggered) return;
    if (_busy || HermesUpdateSession.isActive(widget.connection.id)) return;
    if (_update?['update_available'] != true) return;
    if (widget.connection.onDeviceLoopback) return;
    // Instancia solo-lectura: la auto-actualización se salta en silencio.
    if (widget.connection.readOnly) return;
    if (!await HermesUpdatePreferences.enabled()) return;
    if (!mounted) return;
    // Con App Lock activo, aplicar en auto lanzaría una pantalla de desbloqueo
    // que el usuario no pidió: esta pasada se salta en silencio y la
    // actualización queda disponible como acción manual (spec 028 A-023).
    final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
    if (lock != null && lock.enabled) return;
    _hermesAutoTriggered = true;
    AppFeedback.of(
      context,
    ).notify(FeedbackKind.critical, Strings.of(context).setUpdatingHermesAuto);
    await _applyUpdate(auto: true);
  }

  Future<void> _applyUpdate({bool auto = false}) async {
    // Acción mutante: respeta el modo solo-lectura, como "Borrar
    // conversaciones" (spec 028 A-024). En auto no hay gesto del usuario al
    // que responder, así que se salta sin aviso.
    if (widget.connection.readOnly) {
      if (!auto) showReadOnlyNotice(context);
      return;
    }
    final behind = (_update?['behind'] as num?)?.toInt() ?? 0;
    final method = (_update?['install_method'] ?? 'git').toString();
    // En modo auto saltamos la confirmación (el usuario optó por automático),
    // pero el App Lock de abajo se mantiene como salvaguarda.
    if (!auto) {
      final confirm = await showHermesDialog<bool>(
        context: context,
        title: Strings.of(context).setUpdateHermes,
        message: Strings.of(
          context,
        ).setUpdateBody(behind > 0 ? ' ($behind commits)' : '', method),
        actions: [
          HermesDialogAction(
            label: Strings.of(context).commonCancel,
            value: false,
            style: HermesDialogActionStyle.cancel,
          ),
          HermesDialogAction(label: Strings.of(context).setUpdate, value: true),
        ],
      );
      if (confirm != true || !mounted) return;
    }
    if (auto) {
      // En auto no se lanza un prompt de App Lock no solicitado: si el candado
      // está activo se salta esta pasada en silencio (spec 028 A-023).
      final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
      if (lock != null && lock.enabled) return;
    } else if (!await _confirmLock(Strings.of(context).setVerifyToUpdate) ||
        !mounted) {
      return;
    }

    final session = HermesUpdateSession.reserve(
      widget.connection.id,
      previousVersion: (_status?['version'] ?? '').toString().trim(),
    );
    if (session == null) {
      _snack(Strings.of(context).setUpdateAlreadyRunning, FeedbackKind.error);
      return;
    }
    // La instancia queda reservada ANTES del POST: desde aquí ninguna otra
    // acción automática de la app debe tocar sus servicios.
    unawaited(_presentHermesUpdate(session));
    final DashboardUpdateApplyResult applyResult;
    try {
      applyResult = await _client.applyUpdate();
    } catch (e) {
      final message = switch (e) {
        DashboardUpdateRefused refused => refused.message,
        StateError error => error.message.toString(),
        FormatException error => error.message.toString(),
        _ => e.toString().replaceFirst('Exception: ', ''),
      };
      session.abandon(
        HermesUpdateResult(HermesUpdateOutcome.failed, detail: message),
      );
      return;
    }
    session
      ..actionId = applyResult.actionId
      ..responseConfirmed = applyResult.responseConfirmed
      ..attachedToRunningUpdate = applyResult.alreadyRunning
      ..adoptServerTime(applyResult.serverDate);
    if (mounted) {
      _snack(
        applyResult.alreadyRunning
            ? Strings.of(context).setUpdateAlreadyRunning
            : Strings.of(context).setUpdateStarted,
        applyResult.alreadyRunning ? FeedbackKind.error : FeedbackKind.routine,
      );
    }
    unawaited(session.track(hermesUpdateProbesFor(_connection, session)));
  }

  /// Muestra el progreso de una sesión de actualización (recién lanzada o
  /// retomada al volver a Ajustes) y su resultado. El seguimiento real vive
  /// en [HermesUpdateSession]: si esta pantalla se cierra, sigue y libera la
  /// instancia en cuanto Hermes da un resultado.
  Future<void> _presentHermesUpdate(HermesUpdateSession session) async {
    void publish() {
      if (!mounted) return;
      setState(() {
        _updateProgress = HermesUpdateProgress(
          step: switch (session.step.value) {
            HermesUpdateSessionStep.requesting => HermesUpdateStep.requesting,
            HermesUpdateSessionStep.applying => HermesUpdateStep.applying,
            HermesUpdateSessionStep.restarting => HermesUpdateStep.restarting,
            HermesUpdateSessionStep.verifying => HermesUpdateStep.verifying,
          },
          elapsedSeconds: session.elapsedSeconds,
          detail: session.progressLine.value,
        );
      });
    }

    session.step.addListener(publish);
    session.progressLine.addListener(publish);
    // Refresca el contador de segundos aunque el paso no cambie.
    final ticker = Timer.periodic(const Duration(seconds: 1), (_) => publish());
    if (mounted) setState(() => _busy = true);
    publish();
    final HermesUpdateResult result;
    try {
      result = await session.result;
    } finally {
      ticker.cancel();
      session.step.removeListener(publish);
      session.progressLine.removeListener(publish);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _refresh(forceUpdate: true);
    if (!mounted) return;
    final s = Strings.of(context);
    final message = hermesUpdateResultMessage(
      s,
      HermesUpdateResult(
        result.outcome,
        detail: result.detail,
        issue: result.issue,
        version: (result.version ?? _status?['version'] ?? '').toString(),
      ),
    );
    switch (result.outcome) {
      case HermesUpdateOutcome.failed:
        setState(() => _updateProgress = null);
        _snack(message);
        return;
      case HermesUpdateOutcome.partial:
        setState(
          () => _updateProgress = const HermesUpdateProgress(
            step: HermesUpdateStep.unverified,
          ),
        );
        if (result.issue == HermesUpdateIssue.gatewayNotConfirmed) {
          // Code updated, gateway unconfirmed: offer to check it again.
          AppFeedback.of(context).notify(
            FeedbackKind.critical,
            message,
            action: HermesNoticeAction(
              label: s.setUpdateCheckGateway,
              onPressed: () {
                if (mounted) unawaited(_waitForGatewayBack());
              },
            ),
          );
        } else {
          _snack(message, FeedbackKind.critical);
        }
      case HermesUpdateOutcome.unverified:
        setState(
          () => _updateProgress = const HermesUpdateProgress(
            step: HermesUpdateStep.unverified,
          ),
        );
        _snack(message, FeedbackKind.critical);
      case HermesUpdateOutcome.confirmed:
        setState(
          () => _updateProgress = const HermesUpdateProgress(
            step: HermesUpdateStep.done,
          ),
        );
        _snack(message, FeedbackKind.routine);
    }

    // El panel terminal queda unos segundos y luego desaparece.
    await Future.delayed(const Duration(seconds: 6));
    if (mounted) setState(() => _updateProgress = null);
  }

  Future<void> _restartGateway() async {
    // Acción mutante: respeta el modo solo-lectura (spec 028 A-024).
    if (widget.connection.readOnly) {
      showReadOnlyNotice(context);
      return;
    }
    if (HermesUpdateGuard.isActive(widget.connection.id)) {
      _snack(Strings.of(context).setUpdateAlreadyRunning, FeedbackKind.error);
      return;
    }
    final confirm = await showHermesDialog<bool>(
      context: context,
      title: Strings.of(context).setRestartGateway,
      message: Strings.of(context).setRestartGatewayBody,
      actions: [
        HermesDialogAction(
          label: Strings.of(context).commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(label: Strings.of(context).setRestart, value: true),
      ],
    );
    if (confirm != true || !mounted) return;
    if (!await _confirmLock(Strings.of(context).setVerifyToRestart) ||
        !mounted) {
      return;
    }

    setState(() => _busy = true);
    Object? requestError;
    try {
      // Espera resiliente a que el gateway vuelva (en vez de un delay fijo que
      // dejaba la app pillada si el reinicio tardaba). Only a gateway seen
      // running again is announced as restarted.
      final outcome = await runGatewayRestart(
        restart: () async {
          try {
            await _client.restartGateway();
          } catch (e) {
            requestError = e;
            rethrow;
          }
        },
        waitUntilBack: () => _waitForGatewayBack(),
        onRequested: () {
          if (mounted) {
            _snack(
              Strings.of(context).setGatewayRestarting,
              FeedbackKind.routine,
            );
          }
        },
      );
      if (!mounted) return;
      final s = Strings.of(context);
      _snack(
        switch (outcome) {
          GatewayRestartOutcome.back => s.setGatewayRestarted,
          GatewayRestartOutcome.notBack => s.setGatewayNotBack,
          GatewayRestartOutcome.failed => s.setRestartError('$requestError'),
        },
        outcome == GatewayRestartOutcome.back
            ? FeedbackKind.routine
            : FeedbackKind.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _migrateConfig() async {
    // Acción mutante: respeta el modo solo-lectura (spec 028 A-024).
    if (widget.connection.readOnly) {
      showReadOnlyNotice(context);
      return;
    }
    final cur = _status?['config_version'];
    final latest = _status?['latest_config_version'];
    final confirm = await showHermesDialog<bool>(
      context: context,
      title: Strings.of(context).setUpdateConfigSchema,
      message: Strings.of(context).setMigrateBody('$cur', '$latest'),
      actions: [
        HermesDialogAction(
          label: Strings.of(context).commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(label: Strings.of(context).setUpdate, value: true),
      ],
    );
    if (confirm != true || !mounted) return;
    if (!await _confirmLock(Strings.of(context).setVerifyToMigrate) ||
        !mounted) {
      return;
    }

    setState(() => _busy = true);
    try {
      final res = await _client.migrateConfig();
      if (!mounted) return;
      if (res['ok'] == true) {
        _snack(Strings.of(context).setMigrateStarted, FeedbackKind.routine);
        // Es detached: esperamos y refrescamos para confirmar el nuevo número.
        await Future.delayed(const Duration(seconds: 4));
        if (!mounted) return;
        await _refresh();
        if (mounted && !_configOutdated) {
          _snack(Strings.of(context).setConfigUpToDate, FeedbackKind.routine);
        }
      } else {
        _snack(Strings.of(context).setMigrateFailed);
      }
    } catch (e) {
      // Falla suave: nada se rompe, el agente sigue en la versión anterior.
      if (mounted) _snack(Strings.of(context).setMigrateError(e.toString()));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String msg, [FeedbackKind kind = FeedbackKind.error]) {
    AppFeedback.notify(context, kind, msg);
  }

  // ── Diagnóstico derivado de /api/status ──────────────────────────────

  bool get _gatewayUp => _status?['gateway_running'] == true;

  Map<String, String> get _platforms {
    return currentGatewayPlatformStates(_status);
  }

  bool get _configOutdated {
    final cur = (_status?['config_version'] as num?)?.toInt();
    final latest = (_status?['latest_config_version'] as num?)?.toInt();
    return cur != null && latest != null && cur < latest;
  }

  /// Lista de avisos legibles; vacía = todo en orden. La versión del esquema de
  /// config NO es un aviso: el agente funciona igual y solo indica que hay un
  /// esquema más nuevo disponible (migración opcional y aditiva).
  ///
  /// En el agente LOCAL on-device el gateway (multiplexer WS de plataformas) no
  /// se arranca: el chat va por el Mobile Bridge, no por el gateway. Por eso
  /// `gateway_running: false` es lo NORMAL en local y no debe figurar como
  /// aviso (era un falso positivo: "1 aviso, gateway detenido").
  List<String> get _warnings {
    final w = <String>[];
    if (!_gatewayUp && !widget.connection.onDeviceLoopback) {
      w.add(Strings.of(context).setGatewayNotRunning);
    }
    for (final e in _platforms.entries) {
      if (e.value != 'connected') {
        w.add(
          Strings.of(context).setPlatformStatus(
            e.key,
            gatewayPlatformStateLabel(Strings.of(context), e.value),
          ),
        );
      }
    }
    return w;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    // Filas compactas coherentes con el resto de la pantalla en vez de
    // ListTile genérico.
    if (_loading) {
      return HermesPanel(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x4,
            vertical: HermesSpace.x4,
          ),
          child: Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 14),
              // Expanded: at large text the sentence wraps, it does not run
              // past the card.
              Expanded(
                child: Text(
                  Strings.of(context).setCheckingStatus,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: HermesType.valueSize,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_error != null) {
      return HermesPanel(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x4,
            vertical: HermesSpace.x3,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(HIcons.cloud_off_outlined, size: 21, color: colors.error),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Strings.of(context).setStatusUnavailable,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _error!,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(HIcons.refresh, color: colors.textSecondary),
                tooltip: Strings.of(context).commonRetry,
                onPressed: () => _refresh(forceUpdate: true),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        _diagnosticsCard(colors),
        const SizedBox(height: _panelGap),
        _updateCard(),
        // Progreso real de la actualización (barra + paso n/N). Si no hay
        // actualización en curso pero el gateway está volviendo (p. ej. tras
        // "Reiniciar gateway"), se conserva el aviso simple de reinicio.
        if (_updateProgress != null) ...[
          const SizedBox(height: _panelGap),
          HermesUpdateProgressPanel(progress: _updateProgress!),
        ] else if (_waitingGateway) ...[
          const SizedBox(height: _panelGap),
          _restartingBanner(colors),
        ],
        // La auto-actualización de Hermes va por el endpoint del dashboard, que
        // no aplica al agente local (ese se actualiza desde su propio panel).
        if (!widget.connection.onDeviceLoopback) ...[
          const SizedBox(height: _panelGap),
          _hermesAutoUpdateTile(colors),
        ],
        // "Reiniciar gateway" reconecta plataformas del multiplexer; en el
        // agente local on-device no hay gateway ni plataformas, así que la
        // acción no aplica (para reiniciar el agente local está su panel).
        if (!widget.connection.onDeviceLoopback) ...[
          const SizedBox(height: _panelGap),
          _restartCard(colors),
        ],
      ],
    );
  }

  Widget _diagnosticsCard(HermesThemeColors colors) {
    final warnings = _warnings;
    final ok = warnings.isEmpty;
    final version = (_status?['version'] ?? '—').toString();
    final sessions = (_status?['active_sessions'] as num?)?.toInt() ?? 0;

    return HermesPanel(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          HermesSpace.x4,
          14,
          HermesSpace.x2,
          14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: ok ? colors.success : colors.warning,
                    shape: BoxShape.circle,
                  ),
                ),
                SizedBox(width: 10),
                Text(
                  ok
                      ? Strings.of(context).setAllGood
                      : Strings.of(context).setWarningsCount(warnings.length),
                  style: TextStyle(
                    color: ok ? colors.success : colors.warning,
                    fontWeight: FontWeight.w700,
                    fontSize: HermesType.valueSize,
                  ),
                ),
                const Spacer(),
                if (_busy)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    icon: Icon(
                      HIcons.refresh,
                      size: 18,
                      color: colors.textSecondary,
                    ),
                    tooltip: Strings.of(context).setReloadStatus,
                    onPressed: () => _refresh(forceUpdate: true),
                  ),
              ],
            ),
            SizedBox(height: 10),
            // En local el gateway no aplica (el chat va por el bridge); lo que
            // importa es que el agente local responda. `_status != null` aquí
            // significa que el dashboard contestó → agente arriba.
            if (widget.connection.onDeviceLoopback)
              _diagRow(
                colors,
                Strings.of(context).statusLocalAgent,
                Strings.of(context).setStatusRunning,
                true,
              )
            else
              _diagRow(
                colors,
                'gateway',
                _gatewayUp
                    ? Strings.of(context).setStatusRunning
                    : Strings.of(context).setStatusStopped,
                _gatewayUp,
              ),
            for (final e in _platforms.entries)
              _diagRow(
                colors,
                e.key,
                gatewayPlatformStateLabel(Strings.of(context), e.value),
                e.value == 'connected',
              ),
            _diagRow(
              colors,
              Strings.of(context).setSecConfig,
              _configOutdated
                  ? Strings.of(context).setConfigOutdated(
                      '${_status?['config_version']}',
                      '${_status?['latest_config_version']}',
                    )
                  : Strings.of(context).setStatusUpToDate,
              true,
              neutral: _configOutdated,
            ),
            if (_configOutdated) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _migrateConfig,
                  icon: Icon(
                    HIcons.sync_rounded,
                    size: 16,
                    color: colors.accentText,
                  ),
                  label: Text(
                    Strings.of(context).setUpdateSchemaShort(
                      '${_status?['config_version']}',
                      '${_status?['latest_config_version']}',
                    ),
                    style: TextStyle(fontSize: 12.5, color: colors.accentText),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: colors.accent.withValues(alpha: 0.5),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: HermesSpace.x3,
                      vertical: 6,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  Strings.of(context).setAddsNewOptions,
                  style: TextStyle(fontSize: 11, color: colors.textTertiary),
                ),
              ),
            ],
            _diagRow(
              colors,
              Strings.of(context).setActiveSessions,
              sessions == 0
                  ? Strings.of(context).setActiveSessionsIdle
                  : Strings.of(context).setActiveSessionsRunning(sessions),
              true,
              neutral: true,
            ),
            _diagRow(
              colors,
              Strings.of(context).setVersionRow,
              version,
              true,
              neutral: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _diagRow(
    HermesThemeColors colors,
    String label,
    String value,
    bool good, {
    bool neutral = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: TextStyle(
                fontSize: HermesType.supportSize,
                color: colors.textSecondary,
              ),
            ),
          ),
          if (!neutral) ...[
            Icon(
              good ? HIcons.check_circle : HIcons.error_outline,
              size: 14,
              color: good ? colors.success : colors.warning,
            ),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: HermesType.supportSize,
                color: neutral
                    ? colors.textSecondary
                    : (good ? colors.textPrimary : colors.warning),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Aviso mientras el gateway se reinicia tras una actualización: la app espera
  /// con reintentos a que vuelva (ver _waitForGatewayBack) en vez de quedarse
  /// pillada.
  Widget _restartingBanner(HermesThemeColors colors) {
    return HermesPanel(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.x4,
          vertical: 14,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.accent,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                Strings.of(context).setRestartingBanner,
                style: TextStyle(
                  fontSize: HermesType.valueSize,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Política común de auto-actualización para Hermes + Mobile Bridge.
  /// MergeSemantics: el switch y su texto se anuncian como un único control en
  /// TalkBack (spec 028 A-107, spec 035).
  Widget _hermesAutoUpdateTile(HermesThemeColors colors) {
    return HermesPanel(
      child: MergeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpace.x4,
            vertical: HermesSpace.x2,
          ),
          child: Row(
            children: [
              Icon(HIcons.system_update_alt, size: 20, color: colors.accent),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Strings.of(context).setHermesAutoUpdateTitle,
                      style: TextStyle(
                        fontSize: HermesType.bodySize,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      Strings.of(context).setHermesAutoUpdateSub,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _hermesAutoUpdate,
                onChanged: (v) async {
                  setState(() => _hermesAutoUpdate = v);
                  await HermesUpdatePreferences.setEnabled(v);
                  if (v) _maybeAutoUpdateHermes();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _updateCard() {
    final fallbackVersion = (_status?['version'] ?? '—').toString();
    return HermesUpdateCard(
      onRetry: () => _checkUpdate(force: true),
      presentation: _updateChecking
          ? HermesUpdatePresentation.checking(fallbackVersion: fallbackVersion)
          : _updateFailure ??
                HermesUpdatePresentation.fromPayload(
                  _update,
                  fallbackVersion: fallbackVersion,
                ),
      isLocal: _connection.onDeviceLoopback,
      busy: _busy,
      onApply: _applyUpdate,
      onConfigureDashboard: _configureDashboardAccess,
    );
  }

  Widget _restartCard(HermesThemeColors colors) {
    // Fila compacta coherente con el resto de la pantalla en vez de un
    // ListTile genérico: reutiliza _HistoryCleanupActionRow.
    return HermesPanel(
      child: _HistoryCleanupActionRow(
        actionKey: const ValueKey('maintenance-restart-gateway'),
        icon: HIcons.restart_alt,
        title: Strings.of(context).setRestartGateway,
        subtitle: Strings.of(context).setReconnectsPlatforms,
        busy: false,
        onTap: _busy ? null : _restartGateway,
        destructive: false,
      ),
    );
  }
}

class _AboutCard extends StatefulWidget {
  @override
  State<_AboutCard> createState() => _AboutCardState();
}

class _AboutCardState extends State<_AboutCard> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _version = '${info.version}+${info.buildNumber}');
    } catch (e) {
      debugPrint('[settings] no se pudo leer PackageInfo: $e');
      if (!mounted) return;
      setState(() => _version = '1.0.0');
    }
  }

  @override
  Widget build(BuildContext context) {
    // Fila compacta coherente con el resto de la pantalla en vez de un
    // ListTile genérico: reutiliza _HistoryCleanupActionRow.
    return HermesPanel(
      child: _HistoryCleanupActionRow(
        actionKey: const ValueKey('about-hermes-console'),
        icon: HIcons.info_outline,
        title: 'Console',
        subtitle: Strings.of(
          context,
        ).setClientVersion(_version.isNotEmpty ? _version : '…'),
        busy: false,
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const AboutScreen()),
        ),
        destructive: false,
      ),
    );
  }
}

class _HeaderTitleEditScreen extends StatefulWidget {
  const _HeaderTitleEditScreen({required this.initial, required this.colors});
  final String initial;
  final HermesThemeColors colors;

  @override
  State<_HeaderTitleEditScreen> createState() => _HeaderTitleEditScreenState();
}

class _HeaderTitleEditScreenState extends State<_HeaderTitleEditScreen> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return Scaffold(
      backgroundColor: colors.background,
      // L2: the chat's frame, as every screen (it was Material's flat band).
      appBar: HermesAppBar(
        floatingLeading: false,
        title: Text(
          Strings.of(context).setHeaderTitle,
          style: TextStyle(color: colors.textPrimary),
        ),
        leading: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            Strings.of(context).commonCancel,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: HermesType.valueSize,
            ),
          ),
        ),
        leadingWidth: 90,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _ctrl.text),
            child: Text(
              Strings.of(context).commonSave,
              style: TextStyle(
                color: colors.accentText,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(HermesSpace.x5),
        child: TextField(
          controller: _ctrl,
          autofocus: true,
          maxLength: 16,
          textCapitalization: TextCapitalization.characters,
          style: TextStyle(color: colors.textPrimary),
          decoration: InputDecoration(
            hintText: kDefaultHeaderTitle,
            hintStyle: TextStyle(color: colors.textTertiary),
            counterStyle: TextStyle(color: colors.textSecondary),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: colors.divider),
            ),
            focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: colors.accent, width: 2),
            ),
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
      ),
    );
  }
}
