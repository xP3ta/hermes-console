// Hosted connector detail: the member's own switch and per-tool toggles over
// the organisation's locks. Tool edits are a local draft; one Save sends the
// full `disabled_tools` list against the member layer's revision. A stale
// revision keeps the draft and offers "Keep mine" or "Discard".
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../design/hermes_design.dart';
import '../theme/app_theme.dart';
import 'capabilities_repository.dart';
import 'capability_models.dart';
import 'capability_ui.dart';
import 'con_det_header.dart';
import 'connector_logo.dart';
import 'connector_policy.dart';
import '../console_agents/ui/work/work_chrome.dart';
import '../feedback/feedback_policy.dart';

class ConnectorDetailScreen extends StatefulWidget {
  final HostedConnector connector;
  final CapabilitiesRepository repository;
  final bool readOnly;

  /// Called after every confirmed server change so the hub reloads.
  final VoidCallback? onChanged;

  const ConnectorDetailScreen({
    super.key,
    required this.connector,
    required this.repository,
    this.readOnly = false,
    this.onChanged,
  });

  @override
  State<ConnectorDetailScreen> createState() => _ConnectorDetailScreenState();
}

class _ConnectorDetailScreenState extends State<ConnectorDetailScreen> {
  ConnectorPolicy? _policy;
  List<ConnectorTool> _tools = const [];
  bool _toolsFailed = false;
  Set<String> _draft = {};
  Set<String> _baseline = {};
  String? _revision;
  bool _loading = true;
  bool _busy = false;
  bool _signedOut = false;
  Object? _error;

  String get _slug => widget.connector.slug;
  CapabilitiesRepository get _repo => widget.repository;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final toolsRead = _repo
        .connectorTools(_slug)
        .then<List<ConnectorTool>?>((tools) => tools)
        .catchError((Object _) => null);
    try {
      final policy = await _repo.connectorPolicy();
      final tools = await toolsRead;
      if (!mounted) return;
      setState(() {
        _tools = tools ?? const [];
        _toolsFailed = tools == null;
        _adopt(policy, keepDraft: false);
        _loading = false;
      });
    } catch (error) {
      unawaited(toolsRead);
      if (!mounted) return;
      setState(() {
        _signedOut =
            error is CapabilityFailure && error.detail == 'NEEDS_NOUS_AUTH';
        _error = error;
        _loading = false;
      });
    }
  }

  /// Takes the server's rules as the new baseline (and the draft, unless the
  /// user's edits are kept).
  void _adopt(ConnectorPolicy policy, {required bool keepDraft}) {
    _policy = policy;
    _revision = policy.memberRevision;
    _baseline = policy.memberDisabledTools(_slug);
    if (!keepDraft) _draft = {..._baseline};
  }

  bool get _editable =>
      !widget.readOnly && (_policy?.writable ?? false) && !_busy;

  bool get _dirty =>
      _draft.length != _baseline.length || !_draft.containsAll(_baseline);

  void _toggleTool(ConnectorTool tool, bool on) {
    setState(() {
      if (on) {
        _draft.remove(tool.slug);
      } else {
        _draft.add(tool.slug);
      }
    });
  }

  String _failure(Strings s, Object error) {
    final reason = error is CapabilityFailure ? error.detail : '';
    if (reason == 'FORBIDDEN_SCOPE' || reason == 'ORG_ACCESS_DENIED') {
      return s.cphConnectorPolicyForbidden;
    }
    return capabilityFailureMessage(s, error);
  }

  Future<void> _toggleConnector(bool enabled) async {
    final revision = _revision;
    if (revision == null) return;
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    setState(() => _busy = true);
    try {
      await _repo.setConnectorEnabled(
        _slug,
        enabled,
        expectedRevision: revision,
      );
      widget.onChanged?.call();
      final fresh = await _repo.connectorPolicy();
      if (!mounted) return;
      setState(() => _adopt(fresh, keepDraft: true));
    } catch (error) {
      if (!mounted) return;
      if (error is CapabilityFailure && error.detail == 'POLICY_CONFLICT') {
        await _refreshAfterConflict();
        notices.notify(FeedbackKind.error, s.cphConnectorConflictBody);
      } else {
        notices.notify(FeedbackKind.error, _failure(s, error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshAfterConflict() async {
    try {
      final fresh = await _repo.connectorPolicy();
      if (mounted) setState(() => _adopt(fresh, keepDraft: true));
    } catch (_) {}
  }

  Future<void> _save() async {
    final revision = _revision;
    if (revision == null || _busy) return;
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    setState(() => _busy = true);
    var retry = false;
    try {
      final next = await _repo.setConnectorTools(
        _slug,
        disabledToolsToSave(_draft),
        expectedRevision: revision,
      );
      if (!mounted) return;
      setState(() {
        _revision = next;
        _baseline = {..._draft};
      });
      notices.notify(FeedbackKind.routine, s.cphConnectorSaved);
      widget.onChanged?.call();
    } catch (error) {
      if (!mounted) return;
      if (error is CapabilityFailure && error.detail == 'POLICY_CONFLICT') {
        retry = await _resolveConflict();
      } else {
        notices.notify(FeedbackKind.error, _failure(s, error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (retry && mounted) await _save();
  }

  /// Re-reads the rules, keeps the draft and asks. Returns whether to
  /// re-save against the new revision.
  Future<bool> _resolveConflict() async {
    final s = Strings.of(context);
    final ConnectorPolicy fresh;
    try {
      fresh = await _repo.connectorPolicy();
    } catch (error) {
      if (!mounted) return false;
      AppFeedback.notify(context, FeedbackKind.error, _failure(s, error));
      return false;
    }
    if (!mounted) return false;
    final names = {for (final tool in _tools) tool.slug: tool.name};
    final other = fresh.memberDisabledTools(_slug);
    final changed =
        other
            .difference(_baseline)
            .union(_baseline.difference(other))
            .map((slug) => names[slug] ?? slug)
            .toList()
          ..sort();
    final keep = await showHermesDialog<bool>(
      context: context,
      title: s.cphConnectorConflictTitle,
      message: [
        s.cphConnectorConflictBody,
        if (changed.isNotEmpty)
          s.cphConnectorConflictChanged(changed.join(', ')),
      ].join('\n'),
      actions: [
        HermesDialogAction(
          key: const ValueKey('cph-conflict-discard'),
          label: s.cphConnectorDiscard,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('cph-conflict-keep'),
          label: s.cphConnectorKeepMine,
          value: true,
        ),
      ],
    );
    if (!mounted) return false;
    setState(() => _adopt(fresh, keepDraft: keep == true));
    return keep == true;
  }

  /// The label of a facet's group: the server's own `facet` of each tool
  /// (`connectors.tools`), never a guess from its name. A tool the server
  /// did not classify reads «Sin clasificar», even when it is the only kind.
  String _facetLabel(Strings s, ToolFacet facet) => switch (facet) {
    ToolFacet.read => s.conDetFacetRead,
    ToolFacet.write => s.conDetFacetWrite,
    ToolFacet.destructive => s.conDetFacetDanger,
    ToolFacet.unclassified => s.cphToolFacetUnclassified,
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final policy = _policy;
    final connector = widget.connector;

    String? reason;
    if (_signedOut) {
      reason = s.cphConnectorsSignedOut;
    } else if (_error != null) {
      reason = capabilityFailureMessage(s, _error!);
    } else if (widget.readOnly) {
      reason = s.cphReadOnly;
    } else if (policy != null && !policy.writable) {
      // Only a policy with an organisation's or a role's layer is managed by
      // someone else; one with no layers at all is just not editable here.
      reason = policy.layers.isEmpty
          ? s.hilSubConnectorRulesFixed
          : s.cphConnectorPolicyManaged;
    }

    final children = <Widget>[
      ConDetHeader(
        mark: ConnectorLogo(name: connector.slug, title: connector.name),
        name: connector.name,
        // The account's own name is not in the snapshot (it keeps only the
        // connection ids), so the line says the state alone.
        status: HermesStatusText(
          key: const ValueKey('cph-connector-status'),
          label: connector.connected ? s.conDetConnected : s.conDetNotConnected,
          tone: connector.connected
              ? HermesStatusTone.ok
              : HermesStatusTone.neutral,
        ),
      ),
      if (policy != null && !_loading)
        HermesListGroup(children: [_enabledRow(s, policy)]),
      if (reason != null) ...[
        const SizedBox(height: HermesPaneScale.gap),
        _error != null
            ? WorkErrorLine(
                message: reason,
                retryLabel: _signedOut ? null : s.commonRetry,
                onRetry: _signedOut ? null : _load,
              )
            : HermesInlineNotice(message: reason),
      ],
    ];
    if (_loading) {
      children.add(const WorkLoading(key: ValueKey('cph-connector-busy')));
    } else if (policy != null) {
      if (_toolsFailed) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: HermesPaneScale.gap),
            child: Text(
              s.cphConnectorToolsFailed,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
          ),
        );
      }
      for (final group in groupToolsByFacet(_tools)) {
        children.add(HermesSectionHeader(_facetLabel(s, group.facet)));
        children.add(
          HermesListGroup(
            children: [
              for (final tool in group.tools) _toolRow(s, policy, tool),
            ],
          ),
        );
      }
    }

    return WorkSubpage(
      listKey: const ValueKey('cph-connector-list'),
      title: s.conDetTitle,
      bottom: _dirty && _editable
          ? FilledButton.icon(
              key: const ValueKey('cph-connector-save'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(
                  Size.fromHeight(HermesSpace.tap),
                ),
              ),
              icon: const Icon(HIcons.check_rounded, size: 18),
              label: Text(s.commonSave),
              onPressed: _save,
            )
          : null,
      children: children,
    );
  }

  Widget _enabledRow(Strings s, ConnectorPolicy policy) {
    final state = policy.connectorState(_slug);
    return HermesToggleRow(
      key: const ValueKey('cph-connector-enabled'),
      title: s.cphConnectorEnabled,
      subtitle: state.locked ? s.cphConnectorLockedByOrg : null,
      value: state.enabled,
      onChanged: _editable && !state.locked ? _toggleConnector : null,
    );
  }

  Widget _toolRow(Strings s, ConnectorPolicy policy, ConnectorTool tool) {
    final locked = policy.toolLocked(_slug, tool);
    final description = tool.description.trim();
    final row = HermesToggleRow(
      key: ValueKey('cph-tool-${tool.slug}'),
      title: tool.name,
      subtitle: locked
          ? s.cphToolLockedByOrg
          : description.isEmpty
          ? null
          : description,
      value: policy.toolEnabled(_slug, tool, _draft),
      onChanged: _editable && !locked ? (on) => _toggleTool(tool, on) : null,
    );
    return tool.facet == ToolFacet.destructive ? _Danger(child: row) : row;
  }
}

/// A tool the server marks `destructive`: its title in the theme's error
/// colour (the row keeps the shared toggle row; only the text colour it
/// reads from the theme changes, and the section's «Peligroso» says it in
/// words too).
class _Danger extends StatelessWidget {
  const _Danger({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.hermes;
    return Theme(
      data: theme.copyWith(
        extensions: [
          ...theme.extensions.values.where((e) => e is! HermesThemeColors),
          colors.copyWith(textPrimary: colors.error),
        ],
      ),
      child: child,
    );
  }
}
