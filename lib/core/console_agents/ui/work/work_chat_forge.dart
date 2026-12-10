// m1474 (mock approved by the owner, 7 Dec): GitHub and GitLab inside the chat's
// «Cambios», as its segments «Cambios | Pull requests | Issues» of the
// repository of the chat's folder. What this file adds to the forge views
// that already exist (work_forge_view.dart): which repository the folder is
// (its `origin`), the repository chosen for each chat, the selector always
// above the lists and its sheet «Elegir repositorio», the sheet «Trabajar»
// with the agents this server really has, and the line that sends a signed
// out owner to «Conectores». Nothing here commits, pushes or publishes.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart' show showHermesSurface;
import '../../../design/tokens.dart'
    show HermesPaneScale, HermesRadius, HermesSpace, HermesType;
import '../../../models/connection.dart';
import '../../../services/screen_snapshots.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart'
    show HermesSegment, HermesSegmentedControl;
import '../../../widgets/link_brand_icon.dart' show ServiceBrandIcon;
import '../../console_agents_errors.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import 'work_forge_view.dart' show workForgeName;

/// A repository on a forge: `github` or `gitlab`, its `owner/name` (GitLab:
/// with its subgroups) and its host.
typedef WorkForgeRemote = ({String source, String repo, String host});

final RegExp _repoShape = RegExp(r'^[^/\s]+(/[^/\s]+){1,5}$');

/// The plugin's `_segment_ok`: ASCII letters, digits, `._-`, not starting
/// with `-` or `.`, at most 100.
final RegExp _segment = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$');

WorkForgeRemote? _remoteOf(String host, String path) {
  host = host.toLowerCase();
  path = path.replaceAll(RegExp(r'^/+|/+$'), '');
  if (path.endsWith('.git')) path = path.substring(0, path.length - 4);
  final String source;
  if (host == 'github.com' || host == 'www.github.com') {
    source = 'github';
  } else if (host.split('.').contains('gitlab')) {
    source = 'gitlab';
  } else {
    return null;
  }
  // As the plugin's `check_repo`: GitHub owner/name exactly, GitLab a
  // project in up to five groups.
  final parts = path.split('/');
  final count = source == 'github'
      ? parts.length == 2
      : parts.length >= 2 && parts.length <= 6;
  if (!count || !parts.every(_segment.hasMatch)) return null;
  return (source: source, repo: path, host: host);
}

/// The forge repository a remote's [url] names, as the plugin reads it
/// (`forges.py` `parse_remote`): `https://`, `http://`, `ssh://`,
/// `git://` and `git@host:path` on github.com or a host with a `gitlab`
/// label; anything else is null.
WorkForgeRemote? workForgeRemote(String url) {
  final u = url.trim();
  if (u.isEmpty) return null;
  if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://').hasMatch(u)) {
    final scheme = const [
      'https://',
      'http://',
      'ssh://',
      'git://',
    ].where(u.startsWith).firstOrNull;
    if (scheme == null) return null;
    var rest = u.substring(scheme.length);
    final slash = rest.indexOf('/');
    if (slash < 0) return null;
    var host = rest.substring(0, slash);
    rest = rest.substring(slash + 1);
    if (host.contains('@')) host = host.substring(host.lastIndexOf('@') + 1);
    host = host.split(':').first;
    return _remoteOf(host, rest);
  }
  final colon = u.indexOf(':');
  if (colon < 0) return null;
  var host = u.substring(0, colon);
  if (host.contains('/')) return null;
  if (host.contains('@')) host = host.substring(host.lastIndexOf('@') + 1);
  return _remoteOf(host, u.substring(colon + 1));
}

/// The repository of an issue's or pull request's web [url]
/// (`https://github.com/o/r/pull/4`, `https://gitlab.com/g/s/p/-/issues/4`):
/// where the folder's remote could not be read, its items still say it.
WorkForgeRemote? workForgeRemoteOfItem(String url) {
  final link = Uri.tryParse(url.trim());
  if (link == null || link.scheme != 'https' || link.host.isEmpty) return null;
  final parts = link.pathSegments.where((p) => p.isNotEmpty).toList();
  final dash = parts.indexOf('-');
  final path = dash > 0
      ? parts.take(dash).join('/')
      : parts.length >= 2
      ? parts.take(2).join('/')
      : '';
  return path.isEmpty ? null : _remoteOf(link.host, path);
}

/// The `url` of the `origin` remote in a git [config], else of its first
/// remote, or null.
String? workConfigRemoteUrl(String config) {
  String? section;
  String? first;
  for (final raw in const LineSplitter().convert(config)) {
    final line = raw.trim();
    final head = RegExp(r'^\[remote\s+"([^"]+)"\]$').firstMatch(line);
    if (head != null) {
      section = head.group(1);
      continue;
    }
    if (line.startsWith('[')) {
      section = null;
      continue;
    }
    if (section == null) continue;
    final eq = line.indexOf('=');
    if (eq < 0 || line.substring(0, eq).trim().toLowerCase() != 'url') {
      continue;
    }
    final url = line.substring(eq + 1).trim().replaceAll(RegExp(r'^"|"$'), '');
    if (section == 'origin') return url;
    first ??= url;
  }
  return first;
}

String _join(String base, String path) {
  if (path.startsWith('/')) return path;
  final parts = [...base.split('/')];
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.length > 1) parts.removeLast();
    } else {
      parts.add(part);
    }
  }
  return parts.join('/');
}

/// The remote URL of [folder], read through [read] (a server's text
/// file, or null when it cannot be read) as the plugin reads it
/// (`folder_remote`): the `.git` of [folder] or of the nearest folder above
/// it (at most [levels] up), its `config`, or for a copy whose `.git` is a
/// file, the config of the repository its `gitdir` belongs to. Runs
/// nothing.
Future<String?> workFolderRemoteUrl(
  Future<String?> Function(String path) read,
  String folder, {
  int levels = 3,
}) async {
  Future<String?> tryRead(String path) async {
    try {
      return await read(path);
    } on Object {
      return null;
    }
  }

  var dir = folder.length > 1 && folder.endsWith('/')
      ? folder.substring(0, folder.length - 1)
      : folder;
  for (var level = 0; level <= levels; level++) {
    final base = dir == '/' ? '' : dir;
    final config = await tryRead('$base/.git/config');
    if (config != null) return workConfigRemoteUrl(config);
    final dotGit = await tryRead('$base/.git');
    if (dotGit != null) return _fromGitFile(tryRead, dir, dotGit);
    final up = dir.lastIndexOf('/');
    if (dir == '/' || up < 0) return null;
    dir = up == 0 ? '/' : dir.substring(0, up);
  }
  return null;
}

/// A copy's `.git` file: `gitdir: …`, and that folder's `commondir`.
Future<String?> _fromGitFile(
  Future<String?> Function(String path) tryRead,
  String root,
  String dotGit,
) async {
  if (!dotGit.trimLeft().startsWith('gitdir:')) return null;
  final gitdir = _join(root, dotGit.trim().substring(7).trim());
  final common = (await tryRead('$gitdir/commondir'))?.trim();
  final base = common == null || common.isEmpty
      ? gitdir
      : _join(gitdir, common);
  final shared = await tryRead('$base/config');
  return shared == null ? null : workConfigRemoteUrl(shared);
}

/// The repository chosen for one chat instead of its folder's.
@immutable
final class WorkChatRepo {
  const WorkChatRepo({required this.source, required this.repo, this.url = ''});

  final String source;
  final String repo;

  /// Its `https` address (`repos.list` `url`): «Trabajar» clones it.
  final String url;

  Map<String, Object?> toJson() => {'source': source, 'repo': repo, 'url': url};

  static WorkChatRepo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final source = raw['source'];
    final repo = raw['repo'];
    if (source is! String || repo is! String) return null;
    if (!const {'github', 'gitlab'}.contains(source)) return null;
    if (!_repoShape.hasMatch(repo)) return null;
    final url = raw['url'];
    return WorkChatRepo(
      source: source,
      repo: repo,
      url: url is String ? url : '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WorkChatRepo && other.source == source && other.repo == repo;

  @override
  int get hashCode => Object.hash(source, repo);
}

/// The repository each chat shows, kept on the phone by connection and
/// chat (the chat's folder when it has no id).
abstract final class WorkChatRepoMemory {
  static String _key(String connection, String chat) =>
      'work.chat_forge_repo.v1.$connection.$chat';

  static Future<WorkChatRepo?> read(String connection, String chat) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(connection, chat));
      return raw == null ? null : WorkChatRepo.fromJson(jsonDecode(raw));
    } on Object {
      return null;
    }
  }

  /// Null forgets it: the chat shows its folder's repository again.
  static Future<void> write(
    String connection,
    String chat,
    WorkChatRepo? repo,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (repo == null) {
        await prefs.remove(_key(connection, chat));
      } else {
        await prefs.setString(_key(connection, chat), jsonEncode(repo));
      }
    } on Object {
      // Not remembered: the choice holds while the panel is open.
    }
  }
}

/// The plugin says the forge's sign-in or program is missing.
bool workForgeNeedsConnection(Object? error) =>
    error is ConsoleAgentsRpcException &&
    const {
      ConsoleAgentsRpcReason.forgeSignedOut,
      ConsoleAgentsRpcReason.forgeMissing,
      ConsoleAgentsRpcReason.unauthenticated,
    }.contains(error.reason);

/// The brand's own glyph, bare (no tile behind it), in the text colour.
class WorkForgeLogo extends StatelessWidget {
  const WorkForgeLogo({required this.source, this.size = 22, super.key});

  final String source;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: workForgeName(source),
    child: ServiceBrandIcon(
      slug: source == 'gitlab' ? 'gitlab' : 'github',
      color: Theme.of(context).hermes.textPrimary,
      size: size,
    ),
  );
}

/// The repository the tabs read, always above them (mock 1-2): the brand,
/// `owner/repo`, where it comes from and «Cambiar ▾».
class WorkRepoSelector extends StatelessWidget {
  const WorkRepoSelector({
    required this.source,
    required this.name,
    required this.subtitle,
    required this.onTap,
    super.key,
  });

  final String source;
  final String name;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final radius = BorderRadius.circular(HermesRadius.row);
    return Material(
      key: const ValueKey('work-repo-selector'),
      color: colors.surfaceVariant,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.accent),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('work-repo-change'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HermesSpace.tap),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HermesSpace.x3,
              vertical: HermesSpace.x2,
            ),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 30,
                  child: Center(child: WorkForgeLogo(source: source)),
                ),
                const SizedBox(width: HermesSpace.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.body.copyWith(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HermesType.support.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: HermesSpace.x2),
                Text(
                  s.cmbRepoChange,
                  style: HermesType.text.copyWith(color: colors.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What the sheet «Elegir repositorio» answers: the chat's own folder's
/// repository ([repo] null), or another one.
typedef WorkRepoPick = ({WorkChatRepo? repo});

/// «Elegir repositorio» (mock 5): a search, «De este chat» (the folder's
/// repository, ticked when it is the one shown), «GitHub · tus repos» and,
/// only with a GitLab sign-in, «GitLab». Null when closed.
Future<WorkRepoPick?> showWorkRepoPicker(
  BuildContext context, {
  required WorkFeed feed,
  required WorkForgeRemote? chat,
  required String chatSource,
  required String chatName,
  required WorkChatRepo? chosen,
  SavedConnection? snapshotConnection,
  String snapshotProfile = '',
}) => showHermesSurface<WorkRepoPick>(
  context: context,
  surfaceKey: const ValueKey('work-repo-picker'),
  maxHeightFactor: 0.85,
  builder: (sheet) => _RepoPicker(
    feed: feed,
    chat: chat,
    chatSource: chatSource,
    chatName: chatName,
    chosen: chosen,
    snapshotConnection: snapshotConnection,
    snapshotProfile: snapshotProfile,
  ),
);

class _RepoPicker extends StatefulWidget {
  const _RepoPicker({
    required this.feed,
    required this.chat,
    required this.chatSource,
    required this.chatName,
    required this.chosen,
    this.snapshotConnection,
    this.snapshotProfile = '',
  });

  final WorkFeed feed;
  final WorkForgeRemote? chat;

  /// The chat's instance and profile: each forge's repositories are kept
  /// on the phone under them ([ScreenSnapshots]), painted when the sheet
  /// opens and read again behind. Null keeps nothing.
  final SavedConnection? snapshotConnection;
  final String snapshotProfile;

  /// The forge the chat's folder was read on (its remote may be unread).
  final String chatSource;
  final String chatName;
  final WorkChatRepo? chosen;

  @override
  State<_RepoPicker> createState() => _RepoPickerState();
}

/// One forge's repositories in the sheet.
final class _ForgeRepos {
  List<WorkRepo>? repos;
  Object? error;

  /// [repos] came from the phone and no read of this opening has
  /// confirmed them yet.
  bool fromKept = false;
}

/// A repository's open issues and pull requests (mock 5: «3 issues · 1
/// PR»), read by name once its row is shown. Null counts: not read (yet).
final class _RepoCounts {
  int? issues;
  int? prs;
  bool moreIssues = false;
  bool morePrs = false;
}

class _RepoPickerState extends State<_RepoPicker> {
  final TextEditingController _query = TextEditingController();
  final _ForgeRepos _github = _ForgeRepos();

  /// What each shown row read (by `source/owner/name`).
  final Map<String, _RepoCounts> _counts = {};

  /// Rows waiting for their counts, read [_parallel] at a time.
  final List<(String, String)> _waiting = [];
  int _reading = 0;
  static const int _parallel = 4;

  /// Null until GitLab says it is signed in (or what was kept of it is
  /// painted while its status is read): no section without it.
  _ForgeRepos? _gitlab;

  /// The server reads repositories by name (`repos`, §10.28): only then
  /// are the owner's own offered.
  bool get _byName => widget.feed.supports(WorkFeature.repos);

  @override
  void initState() {
    super.initState();
    if (!_byName) return;
    final gitlab = widget.feed.supports(WorkFeature.forges);
    _showKept('github');
    if (gitlab) _showKept('gitlab');
    unawaited(_read('github', _github));
    if (gitlab) unawaited(_readGitlab());
  }

  /// [source]'s repositories as last read on this instance and profile:
  /// painted at once (from memory, else from storage unless a read came
  /// first); the read behind replaces them. GitLab's section comes with
  /// them until its status says otherwise.
  void _showKept(String source) {
    final connection = widget.snapshotConnection;
    if (connection == null) return;
    void show(List<WorkRepo> kept) {
      final into = source == 'github' ? _github : (_gitlab ??= _ForgeRepos());
      into
        ..repos = kept
        ..fromKept = true;
    }

    final kept = ScreenSnapshots.peek(
      _keptRepos,
      connection,
      widget.snapshotProfile,
      scope: source,
    );
    if (kept != null) {
      show(kept);
      return;
    }
    unawaited(
      ScreenSnapshots.load(
        _keptRepos,
        connection,
        widget.snapshotProfile,
        scope: source,
      ).then((kept) {
        if (kept == null || !mounted) return;
        if (source == 'gitlab' && _gitlabStatus == false) return;
        final into = source == 'github' ? _github : _gitlab;
        if (into != null && (into.repos != null || into.error != null)) {
          return;
        }
        setState(() => show(kept));
      }),
    );
  }

  /// What GitLab's status said this opening: null until it answers.
  bool? _gitlabStatus;

  /// Keeps [repos] as [source]'s last read; null forgets them (signed
  /// out): nothing kept is painted next time.
  void _keep(String source, List<WorkRepo>? repos) {
    final connection = widget.snapshotConnection;
    if (connection == null) return;
    ScreenSnapshots.save(
      _keptRepos,
      connection,
      widget.snapshotProfile,
      repos,
      scope: source,
    );
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _read(String source, _ForgeRepos into) async {
    try {
      final result = await widget.feed.run(
        (client) => client.listRepos(source: source),
      );
      _keep(source, result.repos);
      if (!mounted) return;
      setState(() {
        into
          ..repos = result.repos
          ..fromKept = false;
      });
    } on Object catch (error) {
      if (workForgeNeedsConnection(error)) _keep(source, null);
      if (!mounted) return;
      // Kept rows are no proof the forge answers: a failed first read
      // shows its failure as before.
      setState(() {
        if (into.fromKept) {
          into
            ..repos = null
            ..fromKept = false;
        }
        into.error = error;
      });
    }
  }

  Future<void> _readGitlab() async {
    try {
      final status = await widget.feed.run(
        (client) => client.forgeStatus('gitlab'),
      );
      if (!status.signedIn) _keep('gitlab', null);
      if (!mounted) return;
      _gitlabStatus = status.signedIn;
      if (!status.signedIn) {
        if (_gitlab != null) setState(() => _gitlab = null);
        return;
      }
      final repos = _gitlab ?? _ForgeRepos();
      setState(() => _gitlab = repos);
      await _read('gitlab', repos);
    } on Object {
      // No GitLab here: no section (also none of what was kept).
      if (!mounted) return;
      _gitlabStatus = false;
      if (_gitlab != null) setState(() => _gitlab = null);
    }
  }

  /// Asks [repo]'s counts once its row is built (only the rows on screen
  /// are: the list is lazy).
  void _want(String source, String repo) {
    final key = '$source/$repo';
    if (_counts.containsKey(key)) return;
    _counts[key] = _RepoCounts();
    _waiting.add((source, repo));
    _next();
  }

  void _next() {
    while (_reading < _parallel && _waiting.isNotEmpty) {
      final (source, repo) = _waiting.removeAt(0);
      _reading++;
      unawaited(
        _readCounts(source, repo).whenComplete(() {
          _reading--;
          if (mounted) _next();
        }),
      );
    }
  }

  Future<void> _readCounts(String source, String repo) async {
    final counts = _counts['$source/$repo']!;
    Future<void> kind(String kind) async {
      try {
        final result = await widget.feed.run(
          (client) => client.listIssues(
            repo: repo,
            source: source,
            kind: kind,
            filter: 'open',
          ),
        );
        if (!mounted) return;
        setState(() {
          if (kind == 'prs') {
            counts
              ..prs = result.items.length
              ..morePrs = result.more;
          } else {
            counts
              ..issues = result.items.length
              ..moreIssues = result.more;
          }
        });
      } on Object {
        // No count: the row says nothing rather than a false 0.
      }
    }

    await Future.wait([kind('issues'), kind('prs')]);
  }

  /// «3 issues · 1 PR», «sin issues», «2 merge requests»: only once both
  /// were read; until then (or if either failed), nothing.
  String _summary(String source, String repo) {
    final counts = _counts['$source/$repo'];
    final issues = counts?.issues;
    final prs = counts?.prs;
    if (counts == null || issues == null || prs == null) return '';
    final s = Strings.of(context);
    String plus(String text, int n, bool more) =>
        more ? text.replaceFirst('$n', '$n+') : text;
    final parts = [
      if (issues > 0) plus(s.cmbRepoIssuesN(issues), issues, counts.moreIssues),
      if (prs > 0)
        plus(
          source == 'gitlab' ? s.cmbRepoMrsN(prs) : s.cmbRepoPrsN(prs),
          prs,
          counts.morePrs,
        ),
    ];
    return parts.isEmpty ? s.cmbRepoNoIssues : parts.join(' · ');
  }

  bool _matches(String text) {
    final q = _query.text.trim().toLowerCase();
    return q.isEmpty || text.toLowerCase().contains(q);
  }

  Widget _heading(String text, String key) {
    final colors = Theme.of(context).hermes;
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsets.fromLTRB(
        HermesSpace.x1,
        HermesSpace.x3,
        HermesSpace.x1,
        HermesSpace.x1,
      ),
      child: Text(
        text.toUpperCase(),
        style: HermesType.caption.copyWith(
          color: colors.textTertiary,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _row({
    required Key key,
    required String source,
    required String name,
    required String subtitle,
    required bool on,
    required VoidCallback onTap,
  }) {
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.only(bottom: HermesSpace.x1),
      child: Material(
        color: on ? colors.accent.withValues(alpha: 0.14) : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(HermesRadius.control),
          side: BorderSide(color: on ? colors.accent : colors.divider),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: key,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: HermesSpace.tap),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HermesSpace.x3,
                vertical: HermesSpace.x2,
              ),
              child: Row(
                children: [
                  WorkForgeLogo(source: source),
                  const SizedBox(width: HermesSpace.x3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: HermesType.text.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                        if (subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: HermesType.support.copyWith(
                              color: colors.textTertiary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (on)
                    Icon(HIcons.check_rounded, size: 18, color: colors.success),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<WidgetBuilder> _section(String source, _ForgeRepos forge) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final repos = forge.repos;
    WidgetBuilder line(String text) =>
        (_) => Padding(
          padding: const EdgeInsets.all(HermesSpace.x2),
          child: Text(
            text,
            style: HermesType.support.copyWith(color: colors.textSecondary),
          ),
        );
    if (repos == null) {
      if (forge.error != null) {
        return [
          line(
            workForgeNeedsConnection(forge.error)
                ? s.cmbForgeSignedOutTitle(workForgeName(source))
                : s.cmbRepoReadFailed,
          ),
        ];
      }
      return [
        (_) => const Padding(
          padding: EdgeInsets.all(HermesSpace.x2),
          child: Center(child: ConsoleLoader.small()),
        ),
      ];
    }
    final shown = [
      for (final repo in repos)
        if (_matches(repo.nameWithOwner) &&
            !(widget.chat?.source == source &&
                widget.chat?.repo == repo.nameWithOwner))
          repo,
    ];
    if (shown.isEmpty) return [line(s.cmbRepoNone)];
    return [
      for (final repo in shown)
        (_) {
          _want(source, repo.nameWithOwner);
          return _row(
            key: ValueKey('work-repo-row-$source-${repo.nameWithOwner}'),
            source: source,
            name: repo.nameWithOwner,
            subtitle: _summary(source, repo.nameWithOwner),
            on:
                widget.chosen?.source == source &&
                widget.chosen?.repo == repo.nameWithOwner,
            onTap: () => Navigator.of(context).pop<WorkRepoPick>((
              repo: WorkChatRepo(
                source: source,
                repo: repo.nameWithOwner,
                url: repo.url,
              ),
            )),
          );
        },
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final chat = widget.chat;
    final chatSource = chat?.source ?? widget.chatSource;
    final entries = _entries(chatSource);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HermesSpace.x4,
            HermesSpace.x4,
            HermesSpace.x4,
            HermesSpace.x2,
          ),
          child: Text(
            s.cmbRepoPickTitle,
            style: HermesType.title.copyWith(color: colors.textPrimary),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x4),
          child: TextField(
            key: const ValueKey('work-repo-search'),
            controller: _query,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: s.cmbRepoSearch,
              prefixIcon: const Icon(HIcons.search_rounded, size: 18),
              isDense: true,
            ),
          ),
        ),
        // Lazy: only the rows on screen are built, and only those read
        // their counts.
        Flexible(
          child: ListView.builder(
            key: const ValueKey('work-repo-list'),
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x4,
              HermesSpace.x1,
              HermesSpace.x4,
              HermesSpace.x4,
            ),
            itemCount: entries.length,
            itemBuilder: (context, index) => entries[index](context),
          ),
        ),
      ],
    );
  }

  List<WidgetBuilder> _entries(String chatSource) {
    final s = Strings.of(context);
    final gitlab = _gitlab;
    return [
      if (_matches(widget.chatName)) ...[
        (_) => _heading(s.cmbRepoSectionChat, 'work-repo-section-chat'),
        (_) => _row(
          key: const ValueKey('work-repo-row-chat'),
          source: chatSource,
          name: widget.chatName,
          subtitle: s.cmbRepoFolderOfChat(workForgeName(chatSource)),
          on: widget.chosen == null,
          onTap: () => Navigator.of(context).pop<WorkRepoPick>((repo: null)),
        ),
      ],
      if (_byName) ...[
        (_) => _heading(
          s.cmbRepoSectionYours(workForgeName('github')),
          'work-repo-section-github',
        ),
        ..._section('github', _github),
      ],
      if (gitlab != null) ...[
        (_) => _heading(workForgeName('gitlab'), 'work-repo-section-gitlab'),
        ..._section('gitlab', gitlab),
      ],
    ];
  }
}

/// No sign-in on the forge (mock 4): one line and «Abrir Conectores».
class WorkForgeSignedOut extends StatelessWidget {
  const WorkForgeSignedOut({
    required this.source,
    required this.onConnections,
    super.key,
  });

  final String source;
  final VoidCallback onConnections;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Center(
      key: const ValueKey('work-forge-signed-out'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(HermesSpace.x6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              s.cmbForgeSignedOutTitle(workForgeName(source)),
              textAlign: TextAlign.center,
              style: HermesType.body.copyWith(
                color: colors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HermesSpace.x2),
            Text(
              source == 'gitlab'
                  ? s.cmbForgeSignedOutBodyMr
                  : s.cmbForgeSignedOutBody,
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: HermesSpace.x4),
            FilledButton(
              key: const ValueKey('work-forge-open-connectors'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size(HermesSpace.tap * 4, HermesSpace.tap),
                ),
              ),
              onPressed: onConnections,
              child: Text(s.cmbOpenConnectors),
            ),
          ],
        ),
      ),
    );
  }
}

/// One probe of a repository's open pull requests and issues: what the
/// segments count, or why it could not be read.
final class WorkForgeCounts {
  int? prs;
  int? issues;
  bool morePrs = false;
  bool moreIssues = false;
  Object? error;

  /// The repository its items name (`url`), when one was read.
  WorkForgeRemote? named;
}

/// Reads [kind] of a repository: the chat's [folder], or [repo] by name.
Future<({List<ForgeItem> items, bool more})> workForgeProbe(
  WorkFeed feed, {
  required String source,
  required String kind,
  String? folder,
  WorkChatRepo? repo,
}) => feed.run(
  (client) => client.listIssues(
    folder: repo == null ? folder : null,
    repo: repo?.repo,
    source: source,
    kind: kind,
  ),
);

/// «Cambios» where the agents plugin did not answer (or refused this
/// connection): a folder whose remote is read and is GitHub's or GitLab's
/// keeps its segments, «Pull requests» and «Issues» saying why with
/// «Reintentar»; any other folder (no forge remote, or one that cannot be
/// read) has «Cambios» alone, as one with no remote (m1474).
class WorkForgeUnavailableTabs extends StatefulWidget {
  const WorkForgeUnavailableTabs({
    required this.changes,
    this.readRemote,
    this.folder,
    this.message,
    this.onRetry,
    this.tab = 0,
    this.onTab,
    super.key,
  });

  final Widget changes;

  /// The folder's remote URL (null when it cannot be read): a GitLab one
  /// says «Merge requests»; until it is read as a forge's, «Cambios»
  /// alone.
  final Future<String?> Function()? readRemote;

  /// The chat's folder: another one is read again.
  final String? folder;

  /// What the plugin's connection said, where it says more than «it did
  /// not answer».
  final String? message;

  /// «Reintentar», where the plugin did not answer.
  final VoidCallback? onRetry;

  /// The segment shown first, and each one chosen.
  final int tab;
  final ValueChanged<int>? onTab;

  @override
  State<WorkForgeUnavailableTabs> createState() =>
      _WorkForgeUnavailableTabsState();
}

class _WorkForgeUnavailableTabsState extends State<WorkForgeUnavailableTabs> {
  late int _tab = widget.tab;
  WorkForgeRemote? _remote;

  /// No forge remote read (yet): «Cambios» alone.
  bool get _plain => _remote == null;

  /// The read under way; an older one (another folder's) is dropped.
  int _reading = 0;

  @override
  void initState() {
    super.initState();
    _readRemote();
  }

  @override
  void didUpdateWidget(WorkForgeUnavailableTabs old) {
    super.didUpdateWidget(old);
    if (old.folder == widget.folder) return;
    _remote = null;
    _readRemote();
  }

  void _readRemote() {
    final read = widget.readRemote;
    final reading = ++_reading;
    if (read != null) unawaited(_read(read, reading));
  }

  Future<void> _read(Future<String?> Function() read, int reading) async {
    String? url;
    try {
      url = await read().timeout(const Duration(seconds: 5));
    } on Object {
      // Unread: «Cambios» alone.
    }
    if (!mounted || reading != _reading || url == null) return;
    final remote = workForgeRemote(url);
    if (remote != null) setState(() => _remote = remote);
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final retry = widget.onRetry;
    final line = Center(
      key: const ValueKey('work-forge-unavailable'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(HermesSpace.x6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.message ?? s.cmbForgeUnreachable,
              textAlign: TextAlign.center,
              style: HermesType.text.copyWith(color: colors.textSecondary),
            ),
            if (retry != null) ...[
              const SizedBox(height: HermesSpace.x2),
              TextButton(
                key: const ValueKey('work-forge-unavailable-retry'),
                onPressed: retry,
                child: Text(s.commonRetry),
              ),
            ],
          ],
        ),
      ),
    );
    // «Cambios» alone or with its segments: the same element (never
    // mounted again: it keeps what it read).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_plain)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HermesSpace.x3,
              HermesSpace.x1,
              HermesSpace.x3,
              HermesSpace.x1,
            ),
            child: HermesSegmentedControl<int>(
              key: const ValueKey('work-chat-cambios-tabs'),
              minSegmentHeight: HermesPaneScale.segment,
              // «Merge requests» whole (m1474).
              fitLabels: true,
              value: _tab,
              onChanged: (tab) {
                setState(() => _tab = tab);
                widget.onTab?.call(tab);
              },
              segments: [
                HermesSegment(
                  key: const ValueKey('work-chat-tab-changes'),
                  value: 0,
                  label: s.hilChanges,
                ),
                HermesSegment(
                  key: const ValueKey('work-chat-tab-prs'),
                  value: 1,
                  label: _remote?.source == 'gitlab'
                      ? s.cmbTabMrs
                      : s.cmbPullRequests,
                ),
                HermesSegment(
                  key: const ValueKey('work-chat-tab-issues'),
                  value: 2,
                  label: s.cmbIssues,
                ),
              ],
            ),
          ),
        Expanded(
          key: const ValueKey('work-forge-unavailable-body'),
          child: IndexedStack(
            index: _plain ? 0 : _tab,
            sizing: StackFit.expand,
            children: [widget.changes, line, line],
          ),
        ),
      ],
    );
  }
}

/// How the sheet keeps one forge's repositories ([ScreenSnapshots], scope
/// `github` or `gitlab`): only what a row paints and picks, its
/// `owner/name` and its plain `https` address (none with a user, a query
/// or another path). At most [_keptReposMax] rows and 32 KB; null is
/// what a signed out forge leaves.
const _keptRepos = ScreenSnapshotKind<List<WorkRepo>?>(
  'forge_repos',
  encode: _encodeRepos,
  decode: _decodeRepos,
  maxBytes: _keptReposBytes,
);

const int _keptReposMax = 200;
const int _keptReposBytes = 32 * 1024;

Object? _encodeRepos(List<WorkRepo>? repos) {
  if (repos == null) return null;
  final rows = <Map<String, String>>[];
  // Room for the store's envelope.
  var bytes = 1024;
  for (final repo in repos) {
    if (rows.length >= _keptReposMax) break;
    final row = {
      'name_with_owner': repo.nameWithOwner,
      'url': _plainRepoUrl(repo),
    };
    bytes += utf8.encode(jsonEncode(row)).length + 1;
    // Fewer rows rather than none: a bigger one is not kept at all.
    if (bytes > _keptReposBytes) break;
    rows.add(row);
  }
  return {'repos': rows};
}

/// [repo]'s address only when it is `https://<host>/<owner/name>`.
String _plainRepoUrl(WorkRepo repo) {
  final link = Uri.tryParse(repo.url);
  if (link == null ||
      link.scheme != 'https' ||
      link.host.isEmpty ||
      link.userInfo.isNotEmpty ||
      link.hasPort ||
      link.hasQuery ||
      link.hasFragment ||
      link.path != '/${repo.nameWithOwner}') {
    return '';
  }
  return repo.url;
}

List<WorkRepo>? _decodeRepos(Object? json) {
  if (json is! Map || json['repos'] is! List) return null;
  return [
    for (final row in (json['repos'] as List).take(_keptReposMax))
      if (row is Map && row['name_with_owner'] is String)
        ?WorkRepo.fromJson({
          'name_with_owner': row['name_with_owner'],
          'url': row['url'] is String ? row['url'] : '',
        }),
  ];
}
