// The page of a Git forge's card (GitHub, GitLab) on «Conectores», as the
// approved mock draws it (aprobado/v2/03-github-issues.png, centre): the
// account the server's `gh`/`glab` is signed in as in one row («● Conectado
// · Desconectar», or «Conectar» with the one-time code), the Nous managed
// app of the same name when there is one, then the search and the owner's
// repositories (owner, 28 nov) when the plugin lists them; an older plugin
// says, in one line, that it needs updating for that.
library;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/console_agents_hub.dart';
import '../console_agents/ui/work/work_chrome.dart' show WorkSubpage;
import '../console_agents/ui/work/work_forge_view.dart' show workForgeName;
import '../console_agents/ui/work/work_repos_view.dart';
import '../design/hicons.dart';
import '../design/list.dart' show HermesListGroup;
import '../design/tokens.dart' show HermesPaneScale, HermesType;
import '../models/connection.dart';
import '../theme/app_theme.dart';
import 'connector_forges.dart';
import 'connector_logo.dart';
import 'connectors_directory.dart' show connectorStateColor, connectorStateText;
import 'connectors_model.dart';
import 'connectors_status_list.dart'
    show ConnectorStatusLine, connectorButtonStyle, connectorButtonText;

class ConnectorForgeScreen extends StatelessWidget {
  const ConnectorForgeScreen({
    required this.source,
    required this.forges,
    required this.connection,
    this.hub,
    this.managed,
    this.onManagedOpen,
    this.onManagedVerb,
    super.key,
  });

  /// `github` or `gitlab`.
  final String source;
  final ConnectorForges forges;
  final SavedConnection connection;
  final ConsoleAgentsHub? hub;

  /// The card of the same name, when Nous manages that app too.
  final ConnectorCard? managed;
  final VoidCallback? onManagedOpen;
  final VoidCallback? onManagedVerb;

  static const double _logo = 28;

  @override
  Widget build(BuildContext context) {
    final name = workForgeName(source);
    return WorkSubpage(
      key: ValueKey('conn-forge-$source'),
      title: name,
      body: ListenableBuilder(
        listenable: forges,
        builder: (context, _) {
          final s = Strings.of(context);
          final colors = Theme.of(context).hermes;
          final forge = forges.of(source);
          final signedIn = forge?.signedIn ?? false;
          final header = <Widget>[
            HermesListGroup(
              key: ValueKey('conn-forge-account-$source'),
              children: [_account(context, forge), ?_managed(context)],
            ),
            const SizedBox(height: HermesPaneScale.gap),
          ];
          if (signedIn && forges.reposSupported) {
            return WorkReposList(
              connection: connection,
              feed: forges.feed,
              hub: hub,
              source: source,
              viewer: forge?.user,
              header: header,
            );
          }
          return ListView(
            padding: HermesPaneScale.page,
            children: [
              ...header,
              if (signedIn)
                Text(
                  s.connReposUpdatePlugin,
                  key: const ValueKey('conn-repos-update'),
                  style: HermesType.text.copyWith(color: colors.textSecondary),
                ),
            ],
          );
        },
      ),
    );
  }

  /// «ana  ● Conectado  Desconectar»: who the server's CLI is, in one row.
  Widget _account(BuildContext context, ForgeInput? forge) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final name = workForgeName(source);
    final signedIn = forge?.signedIn ?? false;
    final installed = forge?.installed ?? false;
    final user = forge?.user;
    final String? status;
    final Color tone;
    String? note;
    if (forge == null) {
      status = '…';
      tone = colors.textTertiary;
    } else if (!installed) {
      status = null;
      tone = colors.textTertiary;
      note = s.hilCliMissing(source == 'github' ? 'gh' : 'glab');
    } else if (signedIn) {
      status = s.connStateConnected;
      tone = colors.success;
    } else {
      status = s.hilNotConnected;
      tone = colors.textTertiary;
    }
    final Widget? action = !forges.canWrite || !installed
        ? null
        : signedIn
        ? OutlinedButton(
            key: ValueKey('work-forge-disconnect-$source'),
            style: connectorButtonStyle(context, neutral: true),
            onPressed: () => forges.disconnect(context, source),
            child: Text(s.hilDisconnect),
          )
        : OutlinedButton(
            key: ValueKey('work-forge-connect-$source'),
            style: connectorButtonStyle(context),
            onPressed: forges.busy
                ? null
                : () => forges.connect(context, source),
            child: Text(s.connVerbConnect),
          );
    return ConnectorStatusLine(
      leading: ConnectorLogo(name: source, title: name, size: _logo),
      title: signedIn && user != null && user.isNotEmpty ? user : name,
      note: note,
      word: status,
      wordKey: ValueKey('conn-forge-status-$source'),
      tone: tone,
      trailing: action,
    );
  }

  /// The Nous managed app of the same name, when there is one.
  Widget? _managed(BuildContext context) {
    final card = managed;
    final way = card?.ways.hosted;
    if (card == null || way == null) return null;
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final verb = way.verb;
    return InkWell(
      key: ValueKey('conn-forge-managed-$source'),
      onTap: onManagedOpen,
      child: ConnectorStatusLine(
        leading: ConnectorLogo(
          name: source,
          title: card.name,
          managed: true,
          size: _logo,
        ),
        title: s.connKindManaged,
        word: connectorStateText(s, hostedStateWord(way)),
        tone: connectorStateColor(colors, way.state),
        trailing: verb != null && onManagedVerb != null
            ? OutlinedButton(
                key: ValueKey('conn-forge-managed-verb-$source'),
                style: connectorButtonStyle(context),
                onPressed: onManagedVerb,
                child: Text(connectorButtonText(s, verb)),
              )
            : onManagedOpen != null
            ? Icon(
                HIcons.chevron_right_rounded,
                size: 18,
                color: colors.textTertiary,
              )
            : null,
      ),
    );
  }
}
