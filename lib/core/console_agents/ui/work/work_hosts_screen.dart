// «¿Dónde trabaja?» (mock v2 05): a sheet, never a screen of its own. The
// server itself, the computers it reaches over SSH (§10.8) and, when a
// thread is being placed, the other Hermes servers saved here. Each computer
// says which agents are ready on it; one whose fingerprint was not confirmed
// says so and offers «Confirmar», and nothing runs on it until its
// fingerprint was shown and accepted («Confirmar «X»», «Es la misma»). A tap
// on a computer chooses it (or, when only looking at them, shows what can be
// done with it); pressing and holding shows the same: «Comprobar», «Volver a
// comprobar la huella» (§10.27), «Traer un repositorio» (`repos.clone`,
// §10.19) and «Quitar equipo». «+ Añadir equipo» opens its own page.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/hicons.dart';
import '../../../design/modal.dart';
import '../../../design/tokens.dart';
import '../../../models/connection.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/console_loader.dart';
import '../../../widgets/hermes_premium_ui.dart' show showHermesConfirmDialog;
import '../../console_agents_errors.dart';
import '../../console_agents_hub.dart';
import '../../console_agents_work_client.dart';
import '../../console_agents_work_models.dart';
import '../../work_feed.dart';
import '../agents_texts.dart';
import 'work_actions.dart';
import 'work_add_host_screen.dart';
import 'work_chrome.dart';
import 'work_clone_sheet.dart';
import 'work_form_fields.dart';
import 'work_new_sheet.dart';
import 'work_texts.dart' show workHostName;

/// The computers of a server, to check, confirm, add or remove them: the
/// same sheet, where a tap shows what can be done with a computer.
Future<void> openWorkHosts(
  BuildContext context,
  SavedConnection connection, {
  ConsoleAgentsHub? hub,
}) => showHermesSurface<void>(
  context: context,
  surfaceKey: const ValueKey('work-hosts-sheet'),
  maxHeightFactor: 0.85,
  builder: (_) => WorkHostsSheet(connection: connection, hub: hub),
);

/// Shows a computer's fingerprint («Confirmar «X»») and, when the owner says
/// «Es la misma», trusts exactly it. Returns the trusted computer, or null.
///
/// After `hosts.rescan` (§10.27) [changed] says the key is not the one it
/// had, and [previous] is that one: both are shown before confirming.
Future<WorkComputer?> confirmWorkHost(
  BuildContext context,
  WorkFeed feed,
  WorkComputer computer, {
  bool changed = false,
  String? previous,
}) async {
  final fingerprint = computer.fingerprint;
  if (fingerprint == null || fingerprint.isEmpty) return null;
  final accepted = await showHermesSurface<bool>(
    context: context,
    surfaceKey: const ValueKey('work-trust-sheet'),
    maxHeightFactor: 0.85,
    builder: (sheet) => WorkTrustSheet(
      name: computer.label.isNotEmpty ? computer.label : computer.id,
      fingerprint: fingerprint,
      // A computer that worked before and asks again is not a changed key:
      // since 66f676b the plugin keeps one confirmed line per computer, and
      // one confirmed before without it asks to be confirmed once more. A
      // key that really changed is refused by the server
      // (`fingerprint_mismatch`) and shown here with the fingerprint it sees
      // now (after `hosts.rescan`, with [changed]).
      changed: changed,
      previous: changed ? previous : null,
    ),
  );
  if (accepted != true || !context.mounted) return null;
  try {
    return await feed.run(
      (client) => client.trustHost(computer.id, fingerprint),
    );
  } on Object catch (error) {
    if (context.mounted) showWorkError(context, error);
    return null;
  }
}

/// «Confirmar «X»»: the fingerprint in the code font, what to compare it
/// with, and «Cancelar» | «Es la misma». Pops true only on «Es la misma».
class WorkTrustSheet extends StatelessWidget {
  const WorkTrustSheet({
    required this.name,
    required this.fingerprint,
    this.changed = false,
    this.previous,
    super.key,
  });

  final String name;
  final String fingerprint;
  final bool changed;
  final String? previous;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final previous = this.previous;
    Widget box(String text, {Key? key, String? label, bool dim = false}) =>
        Container(
          key: key,
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            horizontal: HermesPaneScale.cardPadding,
            vertical: HermesSpace.x3,
          ),
          decoration: BoxDecoration(
            color: colors.background,
            borderRadius: BorderRadius.circular(HermesRadius.row),
            border: Border.all(color: colors.divider),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (label != null) ...[
                Text(
                  label,
                  style: HermesType.caption.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: HermesSpace.x1),
              ],
              SelectableText(
                text,
                style: HermesType.mono.copyWith(
                  fontSize: HermesType.valueSize,
                  fontWeight: FontWeight.w600,
                  height: 1.5,
                  color: dim ? colors.textSecondary : colors.textPrimary,
                ),
              ),
            ],
          ),
        );
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HermesSurfaceHeader(title: s.hilNewTrustTitle(name)),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  HermesSpace.x4,
                  0,
                  HermesSpace.x4,
                  HermesSpace.x4,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (changed) ...[
                      Text(
                        s.hilNewTrustChanged,
                        key: const ValueKey('work-trust-changed'),
                        style: HermesType.support.copyWith(color: colors.error),
                      ),
                      const SizedBox(height: HermesSpace.x3),
                    ],
                    if (previous != null) ...[
                      box(
                        previous,
                        key: const ValueKey('ssh-host-key-previous'),
                        label: s.hilHostPreviousFingerprint,
                        dim: true,
                      ),
                      const SizedBox(height: HermesSpace.x2),
                    ],
                    box(
                      fingerprint,
                      key: const ValueKey('work-trust-fingerprint'),
                    ),
                    const SizedBox(height: HermesSpace.x3),
                    Text(
                      s.hilNewTrustBody,
                      style: HermesType.support.copyWith(
                        color: colors.textSecondary,
                        height: 1.45,
                      ),
                    ),
                    if (changed) ...[
                      const SizedBox(height: HermesSpace.x2),
                      // How to read the key on that computer (review v2:
                      // a changed key is checked, never taken on trust).
                      Text(
                        '${s.sshCheckCmd}'
                        'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub -E sha256',
                        key: const ValueKey('work-trust-check-command'),
                        style: HermesType.mono.copyWith(
                          fontSize: HermesType.captionSize,
                          height: 1.4,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: HermesSpace.x4),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            key: const ValueKey('work-trust-cancel'),
                            style: _wide,
                            onPressed: () => Navigator.of(context).pop(false),
                            child: Text(s.commonCancel),
                          ),
                        ),
                        const SizedBox(width: HermesSpace.x3),
                        Expanded(
                          // A changed key: the destructive «Confiar igualmente»,
                          // never the same button as a first trust.
                          child: FilledButton(
                            key: const ValueKey('work-trust-same'),
                            style: changed
                                ? _wide.merge(
                                    FilledButton.styleFrom(
                                      backgroundColor: colors.error,
                                      foregroundColor: colors.onAccent,
                                    ),
                                  )
                                : _wide,
                            onPressed: () => Navigator.of(context).pop(true),
                            child: Text(
                              changed ? s.sshTrustAnyway : s.hilNewTrustSame,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The content of the «Dónde se trabaja» sheet: a tap on a computer shows
/// what can be done with it. Where a thread works is Hermes' choice when it
/// calls work_create (owner, 30 nov): nothing is picked here.
class WorkHostsSheet extends StatefulWidget {
  const WorkHostsSheet({required this.connection, this.hub, super.key});

  final SavedConnection connection;
  final ConsoleAgentsHub? hub;

  @override
  State<WorkHostsSheet> createState() => _WorkHostsSheetState();
}

class _WorkHostsSheetState extends State<WorkHostsSheet> {
  late final WorkFeed _feed = WorkFeed.acquire(
    widget.connection,
    hub: widget.hub,
  );
  List<WorkComputer>? _hosts;
  Object? _error;

  /// The agents ready on each SSH computer (`hosts.agents`), once read.
  final Map<String, List<String>> _agents = {};

  /// Why reading a computer's agents failed, per computer.
  final Map<String, String> _failed = {};
  final Set<String> _checking = {};

  /// Computers whose check said their key is not trusted or changed
  /// (`host_untrusted`, `fingerprint_mismatch`): «Volver a comprobar la
  /// huella» is offered on them (§10.27).
  final Set<String> _keyProblem = {};
  final Set<String> _rescanning = {};

  bool get _canRescan => _feed.supports(WorkFeature.hostsRescan);
  bool get _write => !widget.connection.readOnly;
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    _feed.addListener(_onFeed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onFeed());
  }

  @override
  void dispose() {
    _feed.removeListener(_onFeed);
    _feed.release();
    super.dispose();
  }

  /// The first read waits for the feed to be connected; the server's own
  /// agents follow the feed.
  void _onFeed() {
    if (!mounted) return;
    if (_asked || _feed.client == null) {
      setState(() {});
      return;
    }
    _asked = true;
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final hosts = await _feed.run((client) => client.listHosts());
      if (!mounted) return;
      setState(() => _hosts = hosts);
      for (final host in hosts) {
        if (host.isSsh && host.trusted && !_agents.containsKey(host.id)) {
          unawaited(_check(host, refresh: false));
        }
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  void _replace(WorkComputer computer) {
    final hosts = _hosts;
    if (hosts == null) return;
    setState(() {
      _hosts = [
        for (final host in hosts)
          if (host.id == computer.id) computer else host,
      ];
    });
  }

  /// The agents ready on [computer] (`hosts.agents`); «Comprobar» asks the
  /// computer again ([refresh]).
  Future<void> _check(WorkComputer computer, {bool refresh = true}) async {
    if (!_checking.add(computer.id)) return;
    setState(() {});
    try {
      final agents = await _feed.run(
        (client) => client.hostAgents(computer.id, refresh: refresh),
      );
      if (!mounted) return;
      setState(() {
        _failed.remove(computer.id);
        _agents[computer.id] = [
          for (final agent in agents)
            if (agent.usable) agent.displayName,
        ];
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _agents.remove(computer.id);
        _failed[computer.id] = AgentsTexts.of(context).error(error);
        if (error is ConsoleAgentsRpcException &&
            (error.reason == ConsoleAgentsRpcReason.hostUntrusted ||
                error.reason == ConsoleAgentsRpcReason.fingerprintMismatch)) {
          _keyProblem.add(computer.id);
        }
      });
    } finally {
      if (mounted) setState(() => _checking.remove(computer.id));
    }
  }

  /// «Volver a comprobar la huella» (§10.27): reads the key again. The same
  /// confirmed key changes nothing; another one (or an unconfirmed
  /// computer) is shown, with the one before when it changed, and trusted
  /// only if the owner confirms it. Never trusted by itself.
  Future<void> _rescan(WorkComputer computer) async {
    if (!_rescanning.add(computer.id)) return;
    setState(() {});
    try {
      final result = await _feed.run(
        (client) => client.rescanHost(computer.id),
      );
      if (!mounted) return;
      _replace(result.computer);
      if (result.computer.trusted) {
        setState(() {
          _keyProblem.remove(computer.id);
          _failed.remove(computer.id);
        });
        showWorkNotice(context, Strings.of(context).hilHostRescanSame);
        return;
      }
      final trusted = await confirmWorkHost(
        context,
        _feed,
        result.computer,
        changed: result.changed,
        previous: result.previousFingerprint,
      );
      if (trusted != null && mounted) {
        _replace(trusted);
        setState(() {
          _keyProblem.remove(computer.id);
          _failed.remove(computer.id);
        });
      }
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _rescanning.remove(computer.id));
    }
  }

  /// «Confirmar»: the fingerprint sheet.
  Future<void> _confirm(WorkComputer computer) async {
    final trusted = await confirmWorkHost(context, _feed, computer);
    if (trusted == null || !mounted) return;
    _replace(trusted);
    unawaited(_check(trusted, refresh: false));
  }

  Future<void> _remove(WorkComputer computer) async {
    final s = Strings.of(context);
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilRemoveHost,
      message: s.hilRemoveHostBody(computer.label),
      confirmLabel: s.hilRemove,
      cancelLabel: s.commonCancel,
      destructive: true,
    );
    if (!sure || !mounted) return;
    try {
      await _feed.run((client) => client.removeHost(computer.id));
      if (!mounted) return;
      _agents.remove(computer.id);
      await _load();
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    }
  }

  /// «+ Añadir equipo»: its page, then its fingerprint.
  Future<void> _add() async {
    final computer = await showWorkAddHost(context, _feed);
    if (computer == null || !mounted) return;
    await _load();
    if (!mounted || computer.trusted) return;
    await _confirm(computer);
  }

  /// «Traer un repositorio» on [host]: when it is cloned, a thread can
  /// start there.
  Future<void> _clone(WorkComputer host) async {
    final folder = await showWorkClone(
      context,
      feed: _feed,
      computer: host.isSsh ? host : null,
    );
    if (folder == null || !mounted) return;
    await showNewWork(
      context,
      widget.connection,
      _feed,
      hub: widget.hub,
      host: host.isSsh ? host.id : null,
      folder: folder,
    );
  }

  bool _untrusted(WorkComputer host) => host.isSsh && !host.trusted;

  /// The names of the agents ready on [host], or null while not known.
  List<String>? _agentsOf(WorkComputer host) {
    if (host.isSsh) return _agents[host.id];
    final ready = [
      for (final agent in _feed.agents)
        if (agent.usable) agent.displayName,
    ];
    // The server's own list: unknown until the feed has read it.
    return _agents[host.id] ?? (ready.isEmpty ? null : ready);
  }

  /// A computer whose agents were read and none is ready: shown, muted,
  /// never chosen.
  bool _noAgents(WorkComputer host) =>
      !_untrusted(host) && (_agentsOf(host)?.isEmpty ?? false);

  String? _subtitle(Strings s, WorkComputer host) {
    if (_checking.contains(host.id)) return s.hilSubChecking;
    if (_failed[host.id] case final failed?) return failed;
    if (_untrusted(host)) {
      return host.lastOkAt != null ? s.hilTHostAgain : s.hilNewHostUnconfirmed;
    }
    final agents = _agentsOf(host);
    if (agents != null) {
      return agents.isEmpty ? s.hilNewHostNoAgents : agents.join(' · ');
    }
    return host.isSsh
        ? '${host.user ?? ''}@${host.host ?? ''}:${host.port ?? 22}'
        : null;
  }

  /// What can be done with [host]: a tap while looking at them, a long
  /// press always.
  Future<void> _actions(WorkComputer host) async {
    final s = Strings.of(context);
    final untrusted = _untrusted(host);
    final canClone = _write && _feed.supports(WorkFeature.clone) && !untrusted;
    final choice = await showHermesOptions<String>(
      context: context,
      title: workHostName(s, id: host.id, kind: host.kind, label: host.label),
      surfaceKey: ValueKey('work-host-actions-${host.id}'),
      options: [
        if (untrusted && _write)
          HermesOption(
            key: ValueKey('work-host-confirm-menu-${host.id}'),
            value: 'confirm',
            label: s.hilHostConfirm,
            icon: HIcons.vpn_key_outlined,
          ),
        if (!untrusted)
          HermesOption(
            key: ValueKey('work-host-check-${host.id}'),
            value: 'check',
            label: s.hilCheck,
            icon: HIcons.task_alt_rounded,
          ),
        if (_write && host.isSsh && _canRescan)
          HermesOption(
            key: ValueKey('work-host-rescan-menu-${host.id}'),
            value: 'rescan',
            label: s.hilHostRescan,
            icon: HIcons.fingerprint,
          ),
        if (canClone)
          HermesOption(
            key: ValueKey('work-host-clone-${host.id}'),
            value: 'clone',
            label: s.hilTBringRepo,
            icon: HIcons.download_rounded,
          ),
        if (_write && host.isSsh)
          HermesOption(
            key: ValueKey('work-host-remove-${host.id}'),
            value: 'remove',
            label: s.hilRemoveHost,
            icon: HIcons.delete_outline_rounded,
          ),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'confirm':
        await _confirm(host);
      case 'check':
        await _check(host);
      case 'rescan':
        await _rescan(host);
      case 'clone':
        await _clone(host);
      case 'remove':
        await _remove(host);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final hosts = _hosts;
    final error = _error;
    Widget line(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: colors.divider.withValues(alpha: 0.5)),
        ),
      ),
      child: child,
    );
    return Material(
      key: const ValueKey('work-hosts'),
      type: MaterialType.transparency,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HermesSurfaceHeader(title: s.hilWhere),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: HermesSpace.x3),
                children: [
                  if (hosts == null)
                    error == null
                        ? const WorkLoading()
                        : Padding(
                            padding: const EdgeInsets.all(HermesSpace.x4),
                            child: WorkErrorLine(
                              message: AgentsTexts.of(context).error(error),
                              retryLabel: s.commonRetry,
                              onRetry: _load,
                            ),
                          )
                  else ...[
                    for (final host in hosts) line(_host(context, host)),
                    if (_write)
                      line(
                        InkWell(
                          key: const ValueKey('work-hosts-add'),
                          onTap: _add,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: HermesPaneScale.row,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: HermesPaneScale.cardPadding,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    HIcons.add_rounded,
                                    size: 20,
                                    color: colors.accent,
                                  ),
                                  const SizedBox(width: HermesSpace.x3),
                                  Expanded(
                                    child: Text(
                                      s.hilAddHost,
                                      style: HermesType.body.copyWith(
                                        color: colors.accent,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_write)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          HermesSpace.x4,
                          HermesSpace.x2,
                          HermesSpace.x4,
                          0,
                        ),
                        child: Text(
                          s.hilNewHostsHint,
                          key: const ValueKey('work-hosts-hint'),
                          style: HermesType.support.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One computer: its name, what is ready on it, and at the right
  /// «Confirmar» (not confirmed), «Volver a comprobar la huella» (its key
  /// was refused) or ⋯.
  Widget _host(BuildContext context, WorkComputer host) {
    final s = Strings.of(context);
    final untrusted = _untrusted(host);
    final muted = _noAgents(host);
    final rescan =
        _write &&
        host.isSsh &&
        _canRescan &&
        !untrusted &&
        _keyProblem.contains(host.id);
    final Widget? trailing;
    if (untrusted && _write) {
      trailing = _SmallButton(
        key: ValueKey('work-host-confirm-${host.id}'),
        label: s.hilNewConfirm,
        onPressed: () => _confirm(host),
      );
    } else if (rescan) {
      trailing = IconButton(
        key: ValueKey('work-host-rescan-${host.id}'),
        tooltip: s.hilHostRescan,
        onPressed: _rescanning.contains(host.id) ? null : () => _rescan(host),
        icon: _rescanning.contains(host.id)
            ? const ConsoleLoader.small()
            : const Icon(HIcons.fingerprint),
      );
    } else {
      trailing = const _Chevron(more: true);
    }
    return WorkChoiceRow(
      key: ValueKey('work-host-row-${host.id}'),
      leading: const Icon(HIcons.dns_outlined),
      title: workHostName(s, id: host.id, kind: host.kind, label: host.label),
      subtitle: _subtitle(s, host),
      selected: false,
      muted: muted,
      trailing: trailing,
      onTap: () => _actions(host),
      onLongPress: () => _actions(host),
      longPressHint: s.hilMore,
    );
  }
}

class _Chevron extends StatelessWidget {
  const _Chevron({this.more = false});

  final bool more;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Icon(
      more ? HIcons.more_horiz_rounded : HIcons.chevron_right_rounded,
      size: 20,
      color: Theme.of(context).hermes.textSecondary,
    ),
  );
}

/// «Confirmar» at the right of a row: small to the eye, 48 dp to the touch.
class _SmallButton extends StatelessWidget {
  const _SmallButton({required this.label, required this.onPressed, super.key});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).hermes;
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(HermesSpace.tap, 36),
        tapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: HermesSpace.x4),
        shape: const StadiumBorder(),
        side: BorderSide(color: colors.accent.withValues(alpha: 0.55)),
        foregroundColor: colors.accent,
        // The theme's family: the button style alone has none.
        textStyle: (Theme.of(context).textTheme.labelLarge ?? const TextStyle())
            .merge(HermesType.support)
            .copyWith(fontWeight: FontWeight.w700),
      ),
      onPressed: onPressed,
      child: Text(label),
    );
  }
}

const ButtonStyle _wide = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size.fromHeight(HermesSpace.tap)),
);
