// «Conectores»: the cards of Hermes Desktop's Connectors tab, derived the way
// Desktop derives them. Ported from
// `apps/desktop/src/app/capabilities/connectors/` of hermes-agent (MIT,
// Copyright (c) 2025 Nous Research): `types.ts`, `derive.ts` (hosted, local
// and bundled ways, `mergeCard`, `twinPillOf`, `deriveCards`),
// `derive-page.ts` (groups, segments with counts, search) and
// `connector-kind.ts` (the kind word). Same states, groups, order, verbs and
// reasons; the words are in `Strings` (`conn*`), copied from Desktop's
// `connectorsPage` copy.
//
// What Android adds, and nothing else: a Git forge (`gh`/`glab` on the
// server, through the agents plugin) is one more local way of the card of
// the same slug, so GitHub is ONE card with the server's `gh` and the Nous
// app, as Desktop shows one card for an app that runs both ways.
library;

/// Desktop `ConnectorResidency`.
enum ConnectorResidency { hosted, local }

/// Desktop `ConnectorState`.
enum ConnectorState {
  available,
  broken,
  connected,
  connecting,
  expired,
  off,
  unknown,
}

/// Desktop `ConnectorStateWord`.
enum ConnectorStateWord {
  accessExpired,
  available,
  connected,
  connecting,
  connectionUnknown,
  couldNotConnect,
  offByYourOrganisation,
  offForYou,
  serverConnecting,
  serverError,
  serverNeedsAuth,
  serverOff,
  serverOn,
  serverOnUnused,
}

/// Desktop `ConnectorVerb`.
enum ConnectorVerb {
  authenticate,
  connect,
  install,
  openLogs,
  reconnect,
  stopWaiting,
  tryAgain,
  turnBackOn,
}

/// Desktop `ConnectorReason['key']`.
enum ConnectorReasonKey {
  finishSignIn,
  reconnect,
  serverError,
  serverNeedsAuth,
}

/// Desktop `ConnectorFactKey`.
enum ConnectorFactKey { tools, toolsOff, toolsOn, toolsSomeOn }

/// Desktop `ConnectorGroupId`, in Desktop's `GROUP_ORDER`.
enum ConnectorGroupId { connected, local, available, off }

/// Desktop `ConnectorSegmentId`.
enum ConnectorSegmentId { all, connected, local, available, off }

/// Desktop `LocalServerStatus`.
enum LocalServerStatus { error, needsAuth, off, ok, probing, unknown }

/// Desktop `ConnectorTwinPill`.
enum ConnectorTwin { alsoLocal, hostedTwin }

final class ConnectorFact {
  const ConnectorFact(this.key, this.count, {this.on});

  final ConnectorFactKey key;
  final int count;
  final int? on;
}

final class ConnectorReason {
  const ConnectorReason(this.key, {this.text});

  final ConnectorReasonKey key;

  /// The server's own words, when it gave some (`statusReason`).
  final String? text;
}

/// One hosted (Nous managed) app as the server lists it.
final class HostedConnectorInput {
  const HostedConnectorInput({
    required this.slug,
    required this.connected,
    required this.enabled,
    this.connectionStatus,
    this.description,
    this.statusReason,
    this.accountLabel,
    this.orgLocked = false,
    this.inCatalog = false,
    this.toolsOff,
  });

  final String slug;
  final bool connected;
  final bool enabled;
  final String? connectionStatus;
  final String? description;
  final String? statusReason;
  final String? accountLabel;
  final bool orgLocked;
  final bool inCatalog;
  final int? toolsOff;
}

/// One MCP server of the server's own configuration.
final class LocalServerInput {
  const LocalServerInput({
    required this.name,
    required this.enabled,
    required this.status,
    this.connectorSlug,
    this.description,
    this.inCatalog,
    this.plugin,
    this.title,
    this.toolsOn,
    this.toolsTotal,
    this.unused,
    this.canAuthenticate,
  });

  final String name;
  final bool enabled;
  final LocalServerStatus status;
  final String? connectorSlug;
  final String? description;
  final bool? inCatalog;
  final String? plugin;
  final String? title;
  final int? toolsOn;
  final int? toolsTotal;
  final bool? unused;
  final bool? canAuthenticate;
}

/// A catalog entry the server can install (Desktop `BundledEntryInput`).
final class BundledEntryInput {
  const BundledEntryInput({
    required this.name,
    required this.needsEnv,
    this.connectorSlug,
    this.description,
  });

  final String name;
  final bool needsEnv;
  final String? connectorSlug;
  final String? description;
}

/// The server's `gh`/`glab`, read through the agents plugin (Android only).
final class ForgeInput {
  const ForgeInput({
    required this.source,
    required this.installed,
    required this.signedIn,
    this.user,
    this.canSignIn = true,
  });

  /// `github` or `gitlab`: the slug of the card it joins.
  final String source;
  final bool installed;
  final bool signedIn;
  final String? user;

  /// The plugin can run the one-time-code sign-in (`forges.login`).
  final bool canSignIn;
}

final class ConnectorWayHosted {
  const ConnectorWayHosted({
    required this.connected,
    required this.state,
    this.accountLabel,
    this.fact,
    this.offByOrg = false,
    this.offByMe = false,
    this.reason,
    this.verb,
  });

  final bool connected;
  final ConnectorState state;
  final String? accountLabel;
  final ConnectorFact? fact;
  final bool offByOrg;
  final bool offByMe;
  final ConnectorReason? reason;
  final ConnectorVerb? verb;
}

final class ConnectorWayLocal {
  const ConnectorWayLocal({
    required this.state,
    this.entryName,
    this.fact,
    this.inCatalog,
    this.installed,
    this.needsEnv,
    this.plugin,
    this.reason,
    this.serverEnabled,
    this.serverName,
    this.unused,
    this.verb,
    this.forge,
  });

  final ConnectorState state;
  final String? entryName;
  final ConnectorFact? fact;
  final bool? inCatalog;
  final bool? installed;
  final bool? needsEnv;
  final String? plugin;
  final ConnectorReason? reason;
  final bool? serverEnabled;
  final String? serverName;
  final bool? unused;
  final ConnectorVerb? verb;

  /// Set when this way is the server's `gh`/`glab`.
  final ForgeInput? forge;
}

final class ConnectorWays {
  const ConnectorWays({this.hosted, this.local})
    : assert(hosted != null || local != null);

  final ConnectorWayHosted? hosted;
  final ConnectorWayLocal? local;
}

/// Desktop `ConnectorCardModel`.
final class ConnectorCard {
  const ConnectorCard({
    required this.slug,
    required this.name,
    required this.inCatalog,
    required this.residency,
    required this.state,
    required this.stateWord,
    required this.ways,
    this.description,
    this.fact,
    this.offByOrg = false,
    this.offByMe = false,
    this.plugin,
    this.reason,
    this.verb,
  });

  final String slug;
  final String name;
  final String? description;
  final ConnectorFact? fact;
  final bool inCatalog;
  final bool offByOrg;
  final bool offByMe;
  final String? plugin;
  final ConnectorReason? reason;
  final ConnectorResidency residency;
  final ConnectorState state;
  final ConnectorStateWord stateWord;
  final ConnectorVerb? verb;
  final ConnectorWays ways;

  /// The server's `gh`/`glab` way of this card, if it has one.
  ForgeInput? get forge => ways.local?.forge;

  /// Desktop `cardKey`.
  String get key =>
      ways.hosted == null ? localCardKey(slug) : hostedCardKey(slug);
}

final class ConnectorGroup {
  const ConnectorGroup(this.id, this.cards);

  final ConnectorGroupId id;
  final List<ConnectorCard> cards;
}

final class ConnectorSegment {
  const ConnectorSegment(this.id, this.count);

  final ConnectorSegmentId id;
  final int count;
}

final class ConnectorsFilter {
  const ConnectorsFilter({
    this.query = '',
    this.segment = ConnectorSegmentId.all,
  });

  final String query;
  final ConnectorSegmentId segment;

  ConnectorsFilter copyWith({String? query, ConnectorSegmentId? segment}) =>
      ConnectorsFilter(
        query: query ?? this.query,
        segment: segment ?? this.segment,
      );
}

final class ConnectorPage {
  const ConnectorPage({
    required this.groups,
    required this.hiddenMatches,
    required this.segment,
    required this.segments,
  });

  final List<ConnectorGroup> groups;
  final int hiddenMatches;
  final ConnectorSegmentId segment;
  final List<ConnectorSegment> segments;
}

String hostedCardKey(String slug) => 'hosted:$slug';
String localCardKey(String name) => 'local:$name';

// ── derive.ts ───────────────────────────────────────────────────────────────

typedef _Phase = ({
  ConnectorReasonKey? reason,
  ConnectorState state,
  ConnectorVerb? verb,
});

const Map<String, _Phase> _hostedPhases = {
  'active': (reason: null, state: ConnectorState.connected, verb: null),
  'expired': (
    reason: ConnectorReasonKey.reconnect,
    state: ConnectorState.expired,
    verb: ConnectorVerb.reconnect,
  ),
  'failed': (
    reason: ConnectorReasonKey.reconnect,
    state: ConnectorState.broken,
    verb: ConnectorVerb.tryAgain,
  ),
  'inactive': (
    reason: ConnectorReasonKey.reconnect,
    state: ConnectorState.expired,
    verb: ConnectorVerb.reconnect,
  ),
  'pending': (
    reason: ConnectorReasonKey.finishSignIn,
    state: ConnectorState.connecting,
    verb: ConnectorVerb.stopWaiting,
  ),
  'revoked': (
    reason: ConnectorReasonKey.reconnect,
    state: ConnectorState.expired,
    verb: ConnectorVerb.reconnect,
  ),
};

const _Phase _unknownHostedPhase = (
  reason: null,
  state: ConnectorState.unknown,
  verb: null,
);

const Map<LocalServerStatus, _Phase> _localPhases = {
  LocalServerStatus.error: (
    reason: ConnectorReasonKey.serverError,
    state: ConnectorState.broken,
    verb: ConnectorVerb.openLogs,
  ),
  LocalServerStatus.needsAuth: (
    reason: ConnectorReasonKey.serverNeedsAuth,
    state: ConnectorState.broken,
    verb: ConnectorVerb.authenticate,
  ),
  LocalServerStatus.off: (reason: null, state: ConnectorState.off, verb: null),
  LocalServerStatus.ok: (
    reason: null,
    state: ConnectorState.connected,
    verb: null,
  ),
  LocalServerStatus.probing: (
    reason: null,
    state: ConnectorState.connecting,
    verb: null,
  ),
  LocalServerStatus.unknown: (
    reason: null,
    state: ConnectorState.connecting,
    verb: null,
  ),
};

const Map<ConnectorState, ConnectorStateWord> _hostedWords = {
  ConnectorState.available: ConnectorStateWord.available,
  ConnectorState.broken: ConnectorStateWord.couldNotConnect,
  ConnectorState.connected: ConnectorStateWord.connected,
  ConnectorState.connecting: ConnectorStateWord.connecting,
  ConnectorState.expired: ConnectorStateWord.accessExpired,
  ConnectorState.off: ConnectorStateWord.offForYou,
  ConnectorState.unknown: ConnectorStateWord.connectionUnknown,
};

const Map<ConnectorState, ConnectorStateWord> _localWords = {
  ConnectorState.available: ConnectorStateWord.available,
  ConnectorState.broken: ConnectorStateWord.serverError,
  ConnectorState.connected: ConnectorStateWord.serverOn,
  ConnectorState.connecting: ConnectorStateWord.serverConnecting,
  ConnectorState.expired: ConnectorStateWord.serverError,
  ConnectorState.off: ConnectorStateWord.serverOff,
  ConnectorState.unknown: ConnectorStateWord.serverConnecting,
};

ConnectorWayHosted hostedWay(HostedConnectorInput row) {
  if (row.orgLocked) {
    return ConnectorWayHosted(
      connected: row.connected,
      accountLabel: row.accountLabel,
      offByOrg: true,
      state: ConnectorState.off,
    );
  }
  if (!row.enabled) {
    return ConnectorWayHosted(
      connected: row.connected,
      accountLabel: row.accountLabel,
      offByMe: true,
      state: ConnectorState.off,
      verb: ConnectorVerb.turnBackOn,
    );
  }
  final status = (row.connectionStatus ?? '').isEmpty
      ? 'active'
      : row.connectionStatus!;
  final phase = row.connected
      ? (_hostedPhases[status] ?? _unknownHostedPhase)
      : null;
  if (phase == null) {
    return ConnectorWayHosted(
      connected: row.connected,
      accountLabel: row.accountLabel,
      state: ConnectorState.available,
      verb: ConnectorVerb.connect,
    );
  }
  if (phase.state == ConnectorState.connecting) {
    return ConnectorWayHosted(
      connected: row.connected,
      reason: const ConnectorReason(ConnectorReasonKey.finishSignIn),
      state: phase.state,
      verb: phase.verb,
    );
  }
  final reason = phase.reason;
  final toolsOff = row.toolsOff ?? 0;
  return ConnectorWayHosted(
    connected: row.connected,
    accountLabel: row.accountLabel,
    fact: phase.state == ConnectorState.connected && toolsOff > 0
        ? ConnectorFact(ConnectorFactKey.toolsOff, toolsOff)
        : null,
    reason: reason == null
        ? null
        : ConnectorReason(
            reason,
            text:
                reason == ConnectorReasonKey.reconnect &&
                    (row.statusReason ?? '').isNotEmpty
                ? row.statusReason
                : null,
          ),
    state: phase.state,
    verb: phase.verb,
  );
}

ConnectorFact? _localFact(LocalServerInput server, ConnectorState state) {
  final total = server.toolsTotal;
  if (state != ConnectorState.connected ||
      server.unused == true ||
      total == null) {
    return null;
  }
  final on = server.toolsOn;
  if (on == null) return ConnectorFact(ConnectorFactKey.tools, total);
  return on < total
      ? ConnectorFact(ConnectorFactKey.toolsSomeOn, total, on: on)
      : ConnectorFact(ConnectorFactKey.toolsOn, on);
}

ConnectorWayLocal localWay(LocalServerInput server) {
  final status = server.enabled ? server.status : LocalServerStatus.off;
  final phase = _localPhases[status]!;
  final reason = phase.reason;
  return ConnectorWayLocal(
    fact: _localFact(server, phase.state),
    inCatalog: server.inCatalog,
    installed: true,
    plugin: server.plugin,
    reason: reason == null ? null : ConnectorReason(reason),
    serverEnabled: server.enabled,
    serverName: server.name,
    state: phase.state,
    unused: server.unused,
    verb:
        phase.verb == ConnectorVerb.authenticate &&
            server.canAuthenticate == false
        ? ConnectorVerb.openLogs
        : phase.verb,
  );
}

ConnectorWayLocal bundledWay(BundledEntryInput entry) => ConnectorWayLocal(
  entryName: entry.name,
  inCatalog: true,
  installed: false,
  needsEnv: entry.needsEnv,
  state: ConnectorState.available,
  verb: ConnectorVerb.install,
);

/// The server's `gh`/`glab`: signed in is a connected way (its account is
/// the card's account); signed out offers «Conectar» (the one-time code);
/// a missing CLI is not a way at all.
ConnectorWayLocal? forgeWay(ForgeInput forge) {
  if (!forge.installed) return null;
  if (forge.signedIn) {
    return ConnectorWayLocal(
      forge: forge,
      installed: true,
      serverEnabled: true,
      serverName: forge.source,
      state: ConnectorState.connected,
    );
  }
  return ConnectorWayLocal(
    forge: forge,
    installed: false,
    serverName: forge.source,
    state: ConnectorState.available,
    verb: forge.canSignIn ? ConnectorVerb.connect : null,
  );
}

typedef _Speaker = ({bool hosted, ConnectorWayHosted? h, ConnectorWayLocal? l});

_Speaker _speakerOf(ConnectorWays ways) {
  final hosted = ways.hosted;
  final local = ways.local;
  if (hosted != null && hosted.state != ConnectorState.available) {
    return (hosted: true, h: hosted, l: null);
  }
  if (local?.installed == true) return (hosted: false, h: null, l: local);
  // Android: the server's signed-out `gh` speaks before the Nous app it
  // shares a card with, so «Conectar» signs the server in with the
  // one-time code; the Nous app connects from the card's page.
  if (local?.forge != null && local!.verb != null) {
    return (hosted: false, h: null, l: local);
  }
  return hosted == null
      ? (hosted: false, h: null, l: local)
      : (hosted: true, h: hosted, l: null);
}

ConnectorStateWord hostedStateWord(ConnectorWayHosted way) => way.offByOrg
    ? ConnectorStateWord.offByYourOrganisation
    : _hostedWords[way.state]!;

ConnectorStateWord localWord(ConnectorWayLocal way) {
  if (way.reason?.key == ConnectorReasonKey.serverNeedsAuth) {
    return ConnectorStateWord.serverNeedsAuth;
  }
  // A Git forge reads like an account: «Conectado», never «Activado».
  if (way.forge != null) return _hostedWords[way.state]!;
  return way.state == ConnectorState.connected && way.unused == true
      ? ConnectorStateWord.serverOnUnused
      : _localWords[way.state]!;
}

ConnectorCard mergeCard({
  required String slug,
  required String name,
  required bool inCatalog,
  required ConnectorWays ways,
  String? description,
}) {
  final speaker = _speakerOf(ways);
  final catalog = inCatalog || ways.local?.inCatalog == true;
  if (speaker.hosted) {
    final way = speaker.h!;
    return ConnectorCard(
      slug: slug,
      name: name,
      description: description,
      fact: way.fact,
      inCatalog: catalog,
      reason: way.reason,
      offByOrg: way.offByOrg,
      offByMe: way.offByMe,
      residency: ConnectorResidency.hosted,
      state: way.state,
      stateWord: hostedStateWord(way),
      verb: way.verb,
      ways: ways,
    );
  }
  final way = speaker.l!;
  return ConnectorCard(
    slug: slug,
    name: name,
    description: description,
    fact: way.fact,
    inCatalog: catalog,
    reason: way.reason,
    offByMe: way.state == ConnectorState.off,
    plugin: way.plugin,
    residency: ConnectorResidency.local,
    state: way.state,
    stateWord: localWord(way),
    verb: way.verb,
    ways: ways,
  );
}

/// Desktop `twinPillOf`.
ConnectorTwin? twinPillOf(ConnectorCard card) {
  final hosted = card.ways.hosted;
  if (card.residency == ConnectorResidency.local) {
    return hosted != null && hosted.state != ConnectorState.off
        ? ConnectorTwin.hostedTwin
        : null;
  }
  return card.ways.local?.installed == true ? ConnectorTwin.alsoLocal : null;
}

final class _CardParts {
  HostedConnectorInput? hosted;
  LocalServerInput? local;
  BundledEntryInput? bundled;
  ForgeInput? forge;
}

String _mergeKey(String? connectorSlug, String name) =>
    connectorSlug ?? localCardKey(name);

/// Desktop's `TITLES` (`lib/connector-tools.ts`), plus GitLab (a forge card
/// of Android's).
const Map<String, String> connectorTitles = {
  'gmail': 'Gmail',
  'googlecalendar': 'Google Calendar',
  'googledrive': 'Google Drive',
  'googledocs': 'Google Docs',
  'slack': 'Slack',
  'github': 'GitHub',
  'gitlab': 'GitLab',
  'notion': 'Notion',
  'linear': 'Linear',
  'jira': 'Jira',
  'todoist': 'Todoist',
  'figma': 'Figma',
  'discord': 'Discord',
  'stripe_mcp': 'Stripe',
  'outlook': 'Outlook',
};

/// Desktop `connectorTitle`: the curated title, else the slug read as a
/// name (`google_drive` → «Google Drive», `docs-mcp` → «Docs MCP»).
String connectorTitle(String slug) =>
    connectorTitles[slug] ??
    slug
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .replaceAllMapped(RegExp(r'\b\w'), (m) => m.group(0)!.toUpperCase())
        .replaceAll(RegExp(r'\bMcp\b'), 'MCP');

/// Desktop `deriveCards`, with the server's Git forges as one more way.
List<ConnectorCard> deriveCards({
  List<HostedConnectorInput> hosted = const [],
  List<LocalServerInput> local = const [],
  List<BundledEntryInput> bundled = const [],
  List<ForgeInput> forges = const [],
  Map<String, String> titles = const {},
}) {
  final parts = <String, _CardParts>{};
  _CardParts slot(String key) => parts.putIfAbsent(key, _CardParts.new);
  for (final row in hosted) {
    slot(row.slug).hosted = row;
  }
  for (final server in local) {
    slot(_mergeKey(server.connectorSlug, server.name)).local = server;
  }
  for (final entry in bundled) {
    final at = slot(_mergeKey(entry.connectorSlug, entry.name));
    // An installed server always beats the bundled entry of the same app.
    if (at.local == null) at.bundled = entry;
  }
  for (final forge in forges) {
    final at = slot(forge.source);
    // An MCP server the owner set up under that slug keeps its card; the
    // forge joins only the hosted app (or stands alone).
    if (at.local == null) at.forge = forge;
  }
  final cards = <ConnectorCard>[];
  for (final entry in parts.entries) {
    final p = entry.value;
    final local = p.local != null
        ? localWay(p.local!)
        : p.forge != null
        ? forgeWay(p.forge!)
        : p.bundled != null
        ? bundledWay(p.bundled!)
        : null;
    final hostedWay0 = p.hosted == null ? null : hostedWay(p.hosted!);
    if (hostedWay0 == null && local == null) {
      // A forge whose CLI is missing still has its card when nothing else
      // names it: the page says why it cannot connect.
      final forge = p.forge;
      if (forge == null) continue;
      cards.add(
        ConnectorCard(
          slug: forge.source,
          name: titles[forge.source] ?? connectorTitle(forge.source),
          inCatalog: false,
          residency: ConnectorResidency.local,
          state: ConnectorState.available,
          stateWord: ConnectorStateWord.available,
          ways: ConnectorWays(
            local: ConnectorWayLocal(
              forge: forge,
              installed: false,
              state: ConnectorState.available,
            ),
          ),
        ),
      );
      continue;
    }
    final ways = ConnectorWays(hosted: hostedWay0, local: local);
    final slug =
        p.hosted?.slug ??
        p.local?.name ??
        p.forge?.source ??
        p.bundled?.name ??
        '';
    final key =
        p.hosted?.slug ??
        p.local?.connectorSlug ??
        p.bundled?.connectorSlug ??
        slug;
    final name =
        titles[key] ??
        p.local?.title ??
        connectorTitle(p.local?.name ?? p.bundled?.name ?? slug);
    cards.add(
      mergeCard(
        slug: slug,
        name: name,
        inCatalog: p.hosted?.inCatalog ?? false,
        description:
            p.hosted?.description ??
            p.local?.description ??
            p.bundled?.description,
        ways: ways,
      ),
    );
  }
  return cards;
}

// ── derive-page.ts ──────────────────────────────────────────────────────────

const Map<ConnectorState, int> _stateRank = {
  ConnectorState.available: 5,
  ConnectorState.broken: 0,
  ConnectorState.connected: 4,
  ConnectorState.connecting: 3,
  ConnectorState.expired: 1,
  ConnectorState.off: 6,
  ConnectorState.unknown: 2,
};

const Map<ConnectorState, ConnectorGroupId> _groupOf = {
  ConnectorState.available: ConnectorGroupId.available,
  ConnectorState.broken: ConnectorGroupId.connected,
  ConnectorState.connected: ConnectorGroupId.connected,
  ConnectorState.connecting: ConnectorGroupId.connected,
  ConnectorState.expired: ConnectorGroupId.connected,
  ConnectorState.off: ConnectorGroupId.off,
  ConnectorState.unknown: ConnectorGroupId.connected,
};

ConnectorGroupId groupIdOf(ConnectorCard card) =>
    card.residency == ConnectorResidency.local &&
        card.state != ConnectorState.available
    ? ConnectorGroupId.local
    : _groupOf[card.state]!;

int _byStateThenName(ConnectorCard a, ConnectorCard b) {
  final rank = _stateRank[a.state]! - _stateRank[b.state]!;
  return rank != 0 ? rank : a.name.compareTo(b.name);
}

bool cardMatchesQuery(ConnectorCard card, String query) {
  final needle = query.trim().toLowerCase();
  return needle.isEmpty ||
      card.slug.toLowerCase().contains(needle) ||
      card.name.toLowerCase().contains(needle);
}

List<ConnectorGroup> _groupCards(Iterable<ConnectorCard> cards) {
  final buckets = <ConnectorGroupId, List<ConnectorCard>>{};
  for (final card in cards) {
    buckets.putIfAbsent(groupIdOf(card), () => []).add(card);
  }
  return [
    for (final id in ConnectorGroupId.values)
      if ((buckets[id]?.length ?? 0) > 0)
        ConnectorGroup(id, [...buckets[id]!]..sort(_byStateThenName)),
  ];
}

bool showsAttentionFirst(ConnectorGroup group) =>
    group.cards.length > 1 &&
    group.cards.any(
      (card) =>
          card.state == ConnectorState.broken ||
          card.state == ConnectorState.expired,
    );

ConnectorSegmentId _segmentOf(ConnectorGroupId id) => switch (id) {
  ConnectorGroupId.connected => ConnectorSegmentId.connected,
  ConnectorGroupId.local => ConnectorSegmentId.local,
  ConnectorGroupId.available => ConnectorSegmentId.available,
  ConnectorGroupId.off => ConnectorSegmentId.off,
};

ConnectorPage derivePage(List<ConnectorCard> cards, ConnectorsFilter filter) {
  final matches = cards
      .where((card) => cardMatchesQuery(card, filter.query))
      .toList(growable: false);
  final groups = _groupCards(matches);
  final segments = <ConnectorSegment>[
    if (matches.isNotEmpty)
      ConnectorSegment(ConnectorSegmentId.all, matches.length),
    for (final group in groups)
      ConnectorSegment(_segmentOf(group.id), group.cards.length),
  ];
  final shown = segments.any((s) => s.id == filter.segment)
      ? filter.segment
      : ConnectorSegmentId.all;
  final chosen = shown == ConnectorSegmentId.all
      ? groups
      : groups.where((g) => _segmentOf(g.id) == shown).toList();
  final count = chosen.fold<int>(0, (total, g) => total + g.cards.length);
  return ConnectorPage(
    groups: chosen,
    hiddenMatches:
        shown == ConnectorSegmentId.all || filter.query.trim().isEmpty
        ? 0
        : matches.length - count,
    segment: shown,
    segments: segments,
  );
}

// ── connector-kind.ts ───────────────────────────────────────────────────────

/// Which kind word a card carries (Desktop `connectorKindWord`); the forge
/// kind is Android's (the server's `gh`/`glab` is neither MCP nor managed).
enum ConnectorKind { managed, plugin, catalog, custom, forge }

ConnectorKind connectorKindOf(ConnectorCard card) {
  if (card.residency == ConnectorResidency.hosted) return ConnectorKind.managed;
  if (card.forge != null) return ConnectorKind.forge;
  if (card.plugin != null) return ConnectorKind.plugin;
  return card.ways.local?.inCatalog == true
      ? ConnectorKind.catalog
      : ConnectorKind.custom;
}

/// Desktop `showsCatalogMark`.
bool showsCatalogMark(ConnectorCard card) =>
    card.inCatalog && card.plugin == null;
