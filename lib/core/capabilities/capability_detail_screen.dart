// Capability detail: one action that works now, trust and permissions, and
// secondary actions behind "More". Every action calls the repository for
// real; nothing flips locally until the server confirms it.
import 'package:hermes_android/core/design/hicons.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_localizations.dart';
import '../../main.dart' show HermesAppState;
import '../design/hermes_design.dart';
import '../models/admin_integrations.dart' show McpOAuthFlow;
import '../screens/admin_integrations_copy.dart';
import '../screens/lock_screen.dart';
import '../services/command_risk.dart';
import '../theme/app_theme.dart';
import '../widgets/action_approval.dart';
import '../widgets/hermes_notice.dart';
import '../widgets/mcp_provisioning_surface.dart' show showMcpOAuthFlowSurface;
import '../console_agents/ui/work/work_chrome.dart' show WorkSubpage;
import 'capabilities_repository.dart';
import 'capability_env_sheet.dart';
import 'capability_models.dart';
import 'capability_ui.dart';
import 'con_det_header.dart';
import 'mcp_logs_screen.dart';
import 'mcp_runtime_status.dart';
import 'skill_content_screen.dart';
import 'spp_safety.dart';
import '../feedback/feedback_policy.dart';

enum CapabilityAction { install, update, enable, disable, remove, test, docs }

/// Actions the current snapshot allows, primary first. Pure so it can be
/// tested without widgets.
List<CapabilityAction> capabilityActions(
  CapabilityItem item, {
  required bool readOnly,
}) {
  final docs = Uri.tryParse(item.docsUrl);
  final hasDocs =
      docs != null &&
      docs.scheme.toLowerCase() == 'https' &&
      docs.host.isNotEmpty;
  final out = <CapabilityAction>[];
  if (!readOnly && !item.stateUnknown) {
    if (!item.installed) {
      // Entries on the catalog blocklist are never installable.
      if (item.installId.isNotEmpty && !item.disclosure.isRemoved) {
        out.add(CapabilityAction.install);
      }
    } else {
      if (item.updateAvailable && item.kind == CapabilityKind.plugin) {
        out.add(CapabilityAction.update);
      }
      // Plugins are addressed by canonical key; a keyless row is read-only.
      final togglable =
          item.installedName.isNotEmpty &&
          item.enabled != null &&
          (item.kind != CapabilityKind.plugin || item.installedKey.isNotEmpty);
      if (togglable && item.enabled == false) out.add(CapabilityAction.enable);
      if (togglable && item.enabled == true) out.add(CapabilityAction.disable);
      if (item.kind == CapabilityKind.mcp &&
          item.id.startsWith('mcp:server:')) {
        out.add(CapabilityAction.test);
      }
      if (item.canRemove && item.installedName.isNotEmpty) {
        out.add(CapabilityAction.remove);
      }
    }
  }
  if (hasDocs) out.add(CapabilityAction.docs);
  return out;
}

/// How risky the confirmation of [action] on [item] is. Installing is always
/// high; so is removing a plugin, which is code that ran on the server.
CommandRisk capabilityActionRisk(
  CapabilityItem item,
  CapabilityAction action,
) => switch (action) {
  CapabilityAction.install => CommandRisk.high,
  CapabilityAction.remove =>
    item.kind == CapabilityKind.plugin ? CommandRisk.high : CommandRisk.medium,
  CapabilityAction.update => CommandRisk.medium,
  _ => CommandRisk.low,
};

class CapabilityDetailScreen extends StatefulWidget {
  final CapabilityItem item;
  final CapabilitiesRepository repository;
  final bool readOnly;
  final String instanceId;

  /// `<server label> · <profile>`: where an install lands, shown in its
  /// confirmation.
  final String destinationLabel;

  /// Deep links re-check their destination right before sending: `false`
  /// aborts the install (the link must never follow a changed destination).
  final bool Function()? destinationStillValid;

  /// Called after every confirmed server change so the hub reloads.
  final VoidCallback? onChanged;

  const CapabilityDetailScreen({
    super.key,
    required this.item,
    required this.repository,
    this.readOnly = false,
    this.instanceId = '',
    this.destinationLabel = '',
    this.destinationStillValid,
    this.onChanged,
  });

  @override
  State<CapabilityDetailScreen> createState() => _CapabilityDetailScreenState();
}

class _CapabilityDetailScreenState extends State<CapabilityDetailScreen>
    with WidgetsBindingObserver {
  late CapabilityItem _item = widget.item;
  McpRuntimeRow? _runtime;
  final GlobalKey _moreKey = GlobalKey(debugLabel: 'cph-detail-more');
  final CapabilityActionToken _token = CapabilityActionToken();
  bool _busy = false;

  /// The MCP log is a debugging aid (owner, 30 nov): its row shows only
  /// with the app's own diagnostics preference on (`dev_diagnostics`, the
  /// one the chat reads for its verbose details).
  bool _diagnostics = false;

  CapabilitiesRepository get _repo => widget.repository;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadDiagnostics());
    if (_item.kind == CapabilityKind.mcp && _item.installed) {
      unawaited(_loadRuntime());
    }
  }

  Future<void> _loadDiagnostics() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final on = prefs.getBool('dev_diagnostics') ?? false;
      if (mounted && on != _diagnostics) setState(() => _diagnostics = on);
    } on Object {
      // No preferences to read: the log stays hidden.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _token.cancel();
    super.dispose();
  }

  /// The action loop reads only while the app is in the foreground; coming
  /// back does one status read and carries on only if it still runs.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _token.resume();
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _token.pause();
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// One cached-state read when an MCP server opens; no refresh timer, and
  /// any failure just leaves the static status.
  Future<void> _loadRuntime() async {
    try {
      final all = await _repo.mcpRuntimeStatus();
      if (!mounted) return;
      final row = all[_item.name];
      if (row != null) setState(() => _runtime = row);
    } catch (_) {}
  }

  String _label(Strings s, CapabilityAction action) => switch (action) {
    CapabilityAction.install => s.cphActionInstall,
    CapabilityAction.update => s.cphActionUpdate,
    CapabilityAction.enable => s.cphActionEnable,
    CapabilityAction.disable => s.cphActionDisable,
    CapabilityAction.remove => s.cphActionRemove,
    CapabilityAction.test => s.cphActionTest,
    CapabilityAction.docs => s.cphActionDocs,
  };

  IconData _icon(CapabilityAction action) => switch (action) {
    CapabilityAction.install => HIcons.download_rounded,
    CapabilityAction.update => HIcons.system_update_alt_rounded,
    CapabilityAction.enable => HIcons.toggle_on_outlined,
    CapabilityAction.disable => HIcons.toggle_off_outlined,
    CapabilityAction.remove => HIcons.delete_outline_rounded,
    CapabilityAction.test => HIcons.network_check_rounded,
    CapabilityAction.docs => HIcons.open_in_new_rounded,
  };

  Future<bool> _confirm(CapabilityAction action, {String scanLine = ''}) {
    final s = Strings.of(context);
    final name = _item.name;
    final install = capabilityInstallConfirmation(
      s,
      _item,
      destination: widget.destinationLabel,
    );
    final (title, detail, risk) = switch (action) {
      CapabilityAction.install => (
        install.title,
        scanLine.isEmpty ? install.detail : '${install.detail}\n$scanLine',
        CommandRisk.high,
      ),
      CapabilityAction.remove => (
        s.cphConfirmRemove(name),
        s.cphConfirmRemoveBody,
        capabilityActionRisk(_item, action),
      ),
      CapabilityAction.update => (
        s.cphConfirmUpdate(name),
        '',
        capabilityActionRisk(_item, action),
      ),
      _ => (_label(s, action), name, CommandRisk.low),
    };
    return confirmMutatingAction(
      context,
      instanceId: widget.instanceId,
      readOnlyInstance: widget.readOnly,
      risk: risk,
      title: title,
      detail: detail,
    );
  }

  /// Busy from the first tap to the last step, so a second tap during the
  /// scan, a confirmation or the request can never open a second flow.
  Future<void> _run(CapabilityAction action) async {
    if (_busy) return;
    if (action == CapabilityAction.docs) {
      final uri = Uri.parse(_item.docsUrl);
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    setState(() => _busy = true);
    try {
      await _runAction(action);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runAction(CapabilityAction action) async {
    if (action == CapabilityAction.install) {
      if (!await _confirmInstall()) return;
    } else if (action != CapabilityAction.test && !await _confirm(action)) {
      return;
    }
    if (!mounted) return;
    // Credentials are typed after the confirmation and live only inside this
    // call: the map is cleared as soon as the request has been made.
    final stillValid = widget.destinationStillValid;
    Map<String, String>? env;
    if (action == CapabilityAction.install &&
        _item.kind == CapabilityKind.mcp &&
        _item.env.isNotEmpty) {
      env = await _askEnv(_item.name, _item.env);
      if (env == null || !mounted) return;
    }
    if (action == CapabilityAction.install &&
        stillValid != null &&
        !stillValid()) {
      env?.clear();
      AppFeedback.of(context).notify(
        FeedbackKind.error,
        Strings.of(context).cphLinkDestinationChanged,
        warning: true,
      );
      return;
    }
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    final name = _item.name;
    final progressLabel = switch (action) {
      CapabilityAction.install => s.cphProgressInstalling(name),
      CapabilityAction.remove => s.cphProgressRemoving(name),
      CapabilityAction.update => s.cphProgressUpdating(name),
      CapabilityAction.test => s.cphProgressTesting(name),
      _ => s.cphProgressSaving,
    };
    setState(() => _busy = true);
    try {
      final outcome = await runCapabilityProgress<_Outcome>(
        context,
        label: progressLabel,
        task: (line) => _perform(action, line, env: env),
      );
      if (!mounted) return;
      if (outcome.consent != null) {
        await _handleConsent(outcome.consent!);
        return;
      }
      if (outcome.message.isNotEmpty) {
        final missing = outcome.missingEnv;
        // Only on a route an earlier server response already confirmed: no
        // probe, so nothing is written to learn whether it exists.
        final canAddCredentials =
            missing.isNotEmpty &&
            !widget.readOnly &&
            _repo.supports(CapabilityFeature.envSet) == true;
        notices.notify(
          canAddCredentials
              ? FeedbackKind.undo
              // Missing credentials must be fixed by the user.
              : missing.isNotEmpty
              ? FeedbackKind.critical
              // A test result is what the user asked to see, and a fresh
              // install only reaches new sessions: both stay visible.
              // A change saved but not live yet leaves the user a step to take.
              : outcome.restart
              ? FeedbackKind.critical
              : outcome.ok &&
                    action != CapabilityAction.test &&
                    action != CapabilityAction.install
              ? FeedbackKind.routine
              : outcome.ok
              ? FeedbackKind.critical
              : FeedbackKind.error,
          outcome.message,
          warning: !outcome.ok || missing.isNotEmpty || outcome.restart,
          action: canAddCredentials
              ? HermesNoticeAction(
                  label: s.cphAddCredentials,
                  onPressed: () => _addCredentials(missing),
                )
              : null,
        );
      }
      if (outcome.changed) widget.onChanged?.call();
      if (outcome.next != null) {
        setState(() => _item = outcome.next!);
      } else if (outcome.changed && action == CapabilityAction.remove) {
        Navigator.of(context).pop(true);
      }
    } on CapabilityActionAbandoned {
      // The screen closed or the loop was stopped: nothing to report.
    } catch (error) {
      if (!mounted) return;
      _reportFailure(notices, s, error);
    } finally {
      env?.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _reportFailure(FeedbackSink notices, Strings s, Object error) {
    final kind = capabilityFailureKindOf(error);
    if (kind == CapabilityFailureKind.blockedByScan &&
        _item.kind == CapabilityKind.skill) {
      final findings = error is CapabilityFailure ? error.findings : null;
      notices.notify(
        FeedbackKind.undo,
        findings == null
            ? s.cphBlockedByScanPlain
            : s.cphBlockedByScanCount(findings),
        action: HermesNoticeAction(label: s.cphViewScan, onPressed: _showScan),
      );
      return;
    }
    if (kind == CapabilityFailureKind.blockedByScan &&
        _item.kind == CapabilityKind.plugin) {
      // Plugin scan block: nothing changed. Show the verdict and findings;
      // there is deliberately no override here.
      final detail = error is CapabilityFailure ? error.detail.trim() : '';
      notices.notify(
        FeedbackKind.error,
        detail.isEmpty
            ? s.cphPluginBlockedByScan
            : '${s.cphPluginBlockedByScan}\n$detail',
      );
      return;
    }
    if (kind == CapabilityFailureKind.uncertain) {
      // The request may have landed: refresh once, never retry.
      notices.notify(
        FeedbackKind.error,
        s.cphUncertainRefreshed,
        warning: true,
      );
      widget.onChanged?.call();
      return;
    }
    notices.notify(FeedbackKind.error, capabilityFailureMessage(s, error));
  }

  Future<Map<String, String>?> _askEnv(
    String name,
    List<CapabilityEnvField> fields,
  ) => showHermesSurface<Map<String, String>>(
    context: context,
    surfaceKey: const ValueKey('cph-env-sheet'),
    maxWidth: 440,
    maxHeightFactor: 0.9,
    builder: (_) => CapabilityEnvSheet(name: name, fields: fields),
  );

  /// Credentials a fresh plugin install still needs: exactly those names.
  Future<void> _addCredentials(List<String> names) async {
    final notices = AppFeedback.of(context);
    final s = Strings.of(context);
    final values = await _askEnv(_item.name, [
      for (final name in names) CapabilityEnvField(name: name),
    ]);
    if (values == null || !mounted) return;
    try {
      await _repo.setPluginEnv(values, declared: names);
    } catch (error) {
      if (mounted) _reportFailure(notices, s, error);
    } finally {
      values.clear();
    }
  }

  static String _verdictLine(Strings s, String verdict) {
    final label = switch (verdict) {
      'safe' => s.memShareVerdictSafe,
      'caution' => s.memShareVerdictCaution,
      'dangerous' => s.memShareVerdictDangerous,
      _ => verdict,
    };
    return s.memShareVerdict(label);
  }

  /// The scan as text: verdict, the server's reason, then up to twelve
  /// findings and how many more there are.
  static String _scanText(Strings s, SkillScan scan) {
    const shown = 12;
    return [
      if (scan.verdict.isNotEmpty) _verdictLine(s, scan.verdict),
      if (scan.summary.isNotEmpty) scan.summary,
      if (scan.policyReason.isNotEmpty) scan.policyReason,
      ...scan.findings.take(shown),
      if (scan.findings.length > shown)
        s.sppScanMore(scan.findings.length - shown),
      if (scan.summary.isEmpty && scan.findings.isEmpty) s.cphScanClean,
    ].join('\n');
  }

  /// The line the install confirmation carries about the scan.
  static String _scanLine(Strings s, SkillScan scan) =>
      scan.totalFindings == 0 && scan.findings.isEmpty
      ? s.sppScanClean
      : s.sppScanFindings(
          scan.totalFindings == 0 ? scan.findings.length : scan.totalFindings,
        );

  /// Scans a hub skill before it is installed, then asks. The server's own
  /// policy decides what the person is offered:
  ///  * `block`: nothing to confirm; the findings are shown and that is all.
  ///  * `ask`: the findings, then an explicit "install anyway".
  ///  * `allow`: the usual confirmation, with the scan result in it.
  ///  * no answer (the scan failed on the network): a warning first, then the
  ///    person may continue. This is fail-open ON PURPOSE (a product
  ///    decision): the scan is a courtesy of the server, and a flaky network
  ///    must not make installing impossible. The warning is explicit and the
  ///    confirmation line says the scan was unavailable. Do not turn this
  ///    into a block without that decision being revisited.
  ///  * no scan route on this server: the usual confirmation, unchanged.
  Future<bool> _confirmInstall() async {
    final s = Strings.of(context);
    SkillScan? scan;
    var scanFailed = false;
    if (_item.kind == CapabilityKind.skill &&
        _repo.supports(CapabilityFeature.skillScan) != false) {
      try {
        scan = await runCapabilityProgress<SkillScan>(
          context,
          label: s.sppScanning(_item.name),
          task: (_) => _repo.skillScan(_item.installId),
        );
      } catch (error) {
        scanFailed =
            capabilityFailureKindOf(error) != CapabilityFailureKind.unsupported;
      }
      if (!mounted) return false;
    }
    if (scan != null) {
      switch (scan.gate) {
        case SkillScanGate.block:
          await showHermesDialog<void>(
            context: context,
            surfaceKey: const ValueKey('spp-scan-blocked'),
            title: s.sppScanBlockedTitle,
            message: '${s.sppScanBlockedBody}\n\n${_scanText(s, scan)}',
            actions: [HermesDialogAction(label: s.commonClose, value: null)],
          );
          return false;
        case SkillScanGate.ask:
          final go = await showHermesDialog<bool>(
            context: context,
            surfaceKey: const ValueKey('spp-scan-ask'),
            title: s.sppScanAskTitle,
            message: '${s.sppScanAskBody}\n\n${_scanText(s, scan)}',
            actions: [
              HermesDialogAction(
                label: s.commonCancel,
                value: false,
                style: HermesDialogActionStyle.cancel,
              ),
              HermesDialogAction(
                key: const ValueKey('spp-scan-install-anyway'),
                label: s.sppInstallAnyway,
                value: true,
                style: HermesDialogActionStyle.destructive,
              ),
            ],
          );
          if (go != true || !mounted) return false;
        case SkillScanGate.allow || SkillScanGate.unknown:
          break;
      }
      if (!mounted) return false;
      return _confirm(CapabilityAction.install, scanLine: _scanLine(s, scan));
    }
    if (scanFailed) {
      final go = await showHermesDialog<bool>(
        context: context,
        surfaceKey: const ValueKey('spp-scan-failed'),
        title: s.sppScanFailedTitle,
        message: s.sppScanFailedBody,
        actions: [
          HermesDialogAction(
            label: s.commonCancel,
            value: false,
            style: HermesDialogActionStyle.cancel,
          ),
          HermesDialogAction(
            key: const ValueKey('spp-scan-continue'),
            label: s.sppContinue,
            value: true,
          ),
        ],
      );
      if (go != true || !mounted) return false;
      return _confirm(CapabilityAction.install, scanLine: s.sppScanUnavailable);
    }
    return _confirm(CapabilityAction.install);
  }

  Future<void> _showScan() async {
    if (_busy) return;
    final s = Strings.of(context);
    setState(() => _busy = true);
    try {
      final scan = await _guard(() => _repo.skillScan(_item.installId));
      if (scan == null || !mounted) return;
      await showHermesDialog<void>(
        context: context,
        title: s.cphRowScan,
        message: _scanText(s, scan),
        actions: [HermesDialogAction(label: s.commonClose, value: null)],
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The SKILL.md of a hub skill that is not installed yet, rendered.
  Future<void> _showPreview() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final preview = await _guard(() => _repo.skillPreview(_item.installId));
      if (preview == null || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SkillContentScreen(
            name: _item.name,
            load: () async => preview.skillMd,
            files: preview.files,
            readOnly: true,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The SKILL.md of an installed skill. Only the user's own skills can be
  /// rewritten; the hub's and the built-in ones are overwritten by updates.
  Future<void> _openSkillMd() async {
    if (_busy) return;
    final s = Strings.of(context);
    final item = _item;
    final editable =
        !widget.readOnly &&
        item.provenance == 'agent' &&
        _repo.supports(CapabilityFeature.skillWrite) != false;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SkillContentScreen(
          name: item.name,
          load: () async =>
              (await _repo.skillContent(item.installedName)).content,
          save: editable
              ? (content) =>
                    _repo.updateSkillContent(item.installedName, content)
              : null,
          readOnlyReason: editable || widget.readOnly
              ? null
              : s.sppReadOnlySkill,
          instanceId: widget.instanceId,
          readOnly: widget.readOnly,
          onChanged: widget.onChanged,
        ),
      ),
    );
    // The route may have learned the server has no such route.
    if (mounted) setState(() {});
  }

  /// One on-demand read: a missing route hides the row, other failures notify.
  Future<T?> _guard<T>(Future<T> Function() run) async {
    final notices = AppFeedback.of(context);
    final s = Strings.of(context);
    try {
      return await run();
    } catch (error) {
      if (!mounted) return null;
      if (capabilityFailureKindOf(error) != CapabilityFailureKind.unsupported) {
        notices.notify(FeedbackKind.error, capabilityFailureMessage(s, error));
      }
      setState(() {});
      return null;
    }
  }

  Future<_Outcome> _perform(
    CapabilityAction action,
    ValueNotifier<String> line, {
    Map<String, String>? env,
  }) async {
    final s = Strings.of(context);
    final item = _item;
    final name = item.name;
    void progress(CapabilityActionStatus status) => line.value = status.tail;
    // One result notice: restart, missing credentials, known issues,
    // warnings and live MCP servers that did not connect.
    String pluginNotes(PluginMutationResult result) => [
      '',
      if (result.restartRequired) s.cphRestartRequired,
      if (result.missingEnv.isNotEmpty)
        s.cphMissingEnvNotice(result.missingEnv.join(', ')),
      if (result.knownIssues.isNotEmpty)
        s.cphKnownIssuesNotice(result.knownIssues.join('; ')),
      ...result.warnings,
      for (final notice in result.mcpNotices) s.cphMcpNotConnected(notice),
    ].join('\n');
    String restartNote(PluginMutationResult result) => pluginNotes(result);

    switch (action) {
      case CapabilityAction.install:
        switch (item.kind) {
          case CapabilityKind.skill:
            await _repo.installSkill(
              item.installId,
              onProgress: progress,
              token: _token,
            );
          case CapabilityKind.plugin:
            final result = await _repo.installPlugin(item.installId);
            if (result.consentRequired) {
              return _Outcome.message(s.cphConsentNeeded, ok: false);
            }
            // Installed disabled: the user switches it on from the list.
            return _Outcome(
              message:
                  '${s.cphDoneInstalled(name)}\n${s.pghInstalledDisabled}'
                  '${pluginNotes(result)}',
              next: item.copyWith(installed: true, enabled: false),
              missingEnv: result.missingEnv,
            );
          case CapabilityKind.mcp:
            await _repo.installMcp(
              item.installId,
              environment: env ?? const {},
              declaredEnv: [for (final field in item.env) field.name],
              onProgress: progress,
              token: _token,
            );
        }
        return _Outcome(
          message: item.kind == CapabilityKind.skill
              ? '${s.cphDoneInstalled(name)}\n${s.cphNewSessionsNote}'
              : s.cphDoneInstalled(name),
          next: item.copyWith(
            installed: true,
            enabled: true,
            canRemove: item.kind != CapabilityKind.skill || item.canRemove,
          ),
        );
      case CapabilityAction.update:
        final result = await _repo.updatePlugin(item.installedName);
        if (result.consentRequired) return _Outcome.consent(result);
        return _Outcome(
          message: '${s.cphDoneUpdated(name)}${restartNote(result)}',
          next: item.copyWith(updateAvailable: false),
        );
      case CapabilityAction.enable:
      case CapabilityAction.disable:
        final enabled = action == CapabilityAction.enable;
        var restart = false;
        switch (item.kind) {
          case CapabilityKind.skill:
            await _repo.setSkillEnabled(item.installedName, enabled);
          case CapabilityKind.plugin:
            final result = await _repo.setPluginEnabled(
              item.installedName,
              enabled,
              key: item.installedKey,
            );
            restart = result.restartRequired;
          case CapabilityKind.mcp:
            await _repo.setMcpEnabled(item.installedName, enabled);
        }
        final done = enabled ? s.cphDoneEnabled(name) : s.cphDoneDisabled(name);
        return _Outcome(
          message: restart ? '$done\n${s.cphRestartRequired}' : done,
          next: item.copyWith(enabled: enabled),
          restart: restart,
        );
      case CapabilityAction.remove:
        switch (item.kind) {
          case CapabilityKind.skill:
            await _repo.uninstallSkill(
              item.installedName,
              onProgress: progress,
              token: _token,
            );
          case CapabilityKind.plugin:
            await _repo.removePlugin(item.installedName);
          case CapabilityKind.mcp:
            await _repo.removeMcp(item.installedName);
        }
        // Catalog rows stay meaningful after removal; installed-only rows
        // (configured servers, local skills) leave the detail.
        final catalogRow = item.installId.isNotEmpty;
        return _Outcome(
          message: s.cphDoneRemoved(name),
          next: catalogRow
              ? CapabilityItem(
                  kind: item.kind,
                  id: item.id,
                  name: item.name,
                  description: item.description,
                  category: item.category,
                  source: item.source,
                  trust: item.trust,
                  author: item.author,
                  version: item.version,
                  installId: item.installId,
                  installedName: item.installedName,
                  tags: item.tags,
                  tools: item.tools,
                  requirements: item.requirements,
                  env: item.env,
                  transport: item.transport,
                  command: item.command,
                  url: item.url,
                  docsUrl: item.docsUrl,
                  disclosure: item.disclosure,
                )
              : null,
        );
      case CapabilityAction.test:
        final probe = await _repo.testMcp(item.installedName);
        return _Outcome.message(
          probe.ok ? s.cphTestOk : s.cphTestFailed,
          ok: probe.ok,
        );
      case CapabilityAction.docs:
        return const _Outcome.message('');
    }
  }

  Future<void> _handleConsent(PluginMutationResult pending) async {
    final s = Strings.of(context);
    final accept = await showHermesDialog<bool>(
      context: context,
      title: s.cphConsentTitle(_item.name),
      message: [...pending.deltaLines, ...pending.warnings].join('\n'),
      actions: [
        HermesDialogAction(
          label: s.commonCancel,
          value: false,
          style: HermesDialogActionStyle.cancel,
        ),
        HermesDialogAction(
          key: const ValueKey('cph-consent-accept'),
          label: s.cphConsentAccept,
          value: true,
        ),
      ],
    );
    if (accept != true || !mounted) return;
    final notices = AppFeedback.of(context);
    setState(() => _busy = true);
    try {
      final result = await runCapabilityProgress(
        context,
        label: s.cphProgressUpdating(_item.name),
        task: (_) =>
            _repo.updatePlugin(_item.installedName, acceptCapabilities: true),
      );
      if (!mounted) return;
      // Updated is routine; a restart the user still has to do is not.
      notices.notify(
        result.restartRequired ? FeedbackKind.critical : FeedbackKind.routine,
        '${s.cphDoneUpdated(_item.name)}'
        '${result.restartRequired ? '\n${s.cphRestartRequired}' : ''}',
        warning: result.restartRequired,
      );
      widget.onChanged?.call();
      setState(() => _item = _item.copyWith(updateAvailable: false));
    } catch (error) {
      if (!mounted) return;
      notices.notify(FeedbackKind.error, capabilityFailureMessage(s, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Authorises an OAuth server that is already configured: the lock first
  /// (when there is one), then the server starts the flow and the surface
  /// opens the browser and follows it. The phone never sees the token.
  Future<void> _authorizeMcp() async {
    if (_busy || widget.readOnly) return;
    final label = AdminIntegrationsCopy.of(context).authorize;
    final lock = context.findAncestorStateOfType<HermesAppState>()?.appLock;
    if (lock != null &&
        !await LockScreen.verify(context, lock, reason: label)) {
      return;
    }
    if (!mounted) return;
    final s = Strings.of(context);
    final notices = AppFeedback.of(context);
    setState(() => _busy = true);
    McpOAuthFlow? flow;
    try {
      flow = await _repo.startMcpOAuth(_item.installedName);
    } catch (error) {
      if (mounted) {
        notices.notify(FeedbackKind.error, capabilityFailureMessage(s, error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || flow == null) return;
    await showMcpOAuthFlowSurface(
      context: context,
      gateway: _repo,
      initialFlow: flow,
    );
  }

  Future<void> _openLogs() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => McpLogsScreen(
          repository: _repo,
          server: _item.name,
          stdio: _item.transport == 'stdio',
        ),
      ),
    );
    // The route may have learned the server has no /api/logs.
    if (mounted) setState(() {});
  }

  Future<void> _openMore(List<CapabilityAction> secondary) async {
    final s = Strings.of(context);
    final chosen = await showHermesMenu<CapabilityAction>(
      context: context,
      anchorKey: _moreKey,
      actions: [
        for (final action in secondary)
          HermesAction(
            key: ValueKey('cph-action-${action.name}'),
            value: action,
            label: _label(s, action),
            icon: _icon(action),
            destructive: action == CapabilityAction.remove,
          ),
      ],
    );
    if (chosen != null) await _run(chosen);
  }

  /// A server configured on this profile (not a catalog entry, a skill or a
  /// plugin): the server page of mock v2 07.
  bool get _configuredServer =>
      _item.kind == CapabilityKind.mcp &&
      _item.installed &&
      _item.id.startsWith('mcp:server:');

  @override
  Widget build(BuildContext context) {
    if (_configuredServer) return _buildServer(context);
    final s = Strings.of(context);
    final item = _item;
    final actions = capabilityActions(item, readOnly: widget.readOnly);
    // Remove is never the primary action when anything else is possible:
    // the destructive choice stays one step away, in "More".
    final primary = actions.firstWhere(
      (a) => a != CapabilityAction.docs && a != CapabilityAction.test,
      orElse: () => CapabilityAction.docs,
    );
    final hasPrimary =
        actions.isNotEmpty &&
        primary != CapabilityAction.docs &&
        !(primary == CapabilityAction.remove && actions.length > 1);
    final secondary = [
      for (final action in actions)
        if (!hasPrimary || action != primary) action,
    ];
    final runtime = _runtime;
    final status = runtime == null
        ? capabilityDetailStatus(s, item)
        : mcpRuntimeStatusLabel(s, runtime.status);
    final d = item.disclosure;
    // Catalog rows that are not installed show the whole disclosure text.
    final reading = !item.installed && item.installId.isNotEmpty;
    // Preview and scan are read-only on-demand lookups for hub skills that
    // are not installed yet.
    final skillRows = reading && item.kind == CapabilityKind.skill;

    String? reason;
    if (widget.readOnly) {
      reason = s.cphReadOnly;
    } else if (item.stateUnknown) {
      reason = s.cphStateUnknownBody;
    } else if (d.isRemoved) {
      reason = s.cphRemovedFromCatalog(d.removedReason);
    } else if (!item.installed && item.installId.isEmpty) {
      reason = s.cphNotInstallable;
    } else if (item.installed &&
        item.kind == CapabilityKind.skill &&
        item.provenance == 'bundled') {
      reason = s.cphBuiltIn;
    }

    return HermesDetailScaffold(
      listKey: const ValueKey('cph-detail-list'),
      title: item.name,
      eyebrow: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            capabilityKindIcon(item.kind),
            size: 15,
            color: Theme.of(context).hermes.textSecondary,
          ),
          const SizedBox(width: 6),
          Text(
            capabilityKindLabel(s, item.kind),
            style: HermesType.support.copyWith(
              color: Theme.of(context).hermes.textSecondary,
            ),
          ),
        ],
      ),
      status: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          HermesStatusText(
            key: const ValueKey('cph-detail-status'),
            label: status.label,
            tone: status.tone,
          ),
          if (widget.readOnly)
            HermesTag(
              key: const ValueKey('cph-detail-readonly'),
              label: s.cphReadOnlyTag,
              tone: HermesStatusTone.neutral,
              icon: HIcons.lock_outline_rounded,
            ),
        ],
      ),
      reason: reason,
      primaryAction: hasPrimary
          ? HermesActionButton(
              key: const ValueKey('cph-primary'),
              primary: true,
              label: _label(s, primary),
              icon: _icon(primary),
              onPressed: _busy ? null : () => _run(primary),
            )
          : null,
      actions: [
        if (secondary.isNotEmpty)
          IconButton(
            key: _moreKey,
            tooltip: s.cphMore,
            icon: const Icon(HIcons.more_vert_rounded),
            onPressed: _busy ? null : () => _openMore(secondary),
          ),
      ],
      sections: [
        if (item.description.isNotEmpty && item.description != 'oauth') ...[
          const SizedBox(height: HermesSpace.x4),
          HermesTextBlock(
            text: item.description,
            collapsedLines: reading ? 60 : 6,
          ),
        ],
        HermesSectionHeader(s.cphSecTrust),
        HermesListGroup(
          children: [
            HermesListRow(
              icon: item.trust == CapabilityTrust.official
                  ? HIcons.verified_outlined
                  : HIcons.shield_outlined,
              title: capabilityTrustLabel(s, item.trust),
              subtitle: capabilityTrustBody(s, item.trust),
              subtitleMaxLines: 3,
            ),
            if (item.author.isNotEmpty)
              HermesListRow(
                icon: HIcons.person_outline_rounded,
                title: s.cphRowPublisher,
                value: item.author,
              ),
            // Skip when the source only repeats the trust tier.
            if (item.source.isNotEmpty &&
                item.source.toLowerCase() != item.trust.name)
              HermesListRow(
                icon: HIcons.inventory_2_outlined,
                title: s.cphRowSource,
                value: capabilityLabel(item.source),
              ),
            if (d.repo.isNotEmpty)
              HermesListRow(
                icon: HIcons.code_rounded,
                title: s.cphRowRepo,
                subtitle: d.subdir.isEmpty ? d.repo : '${d.repo} · ${d.subdir}',
                subtitleMaxLines: 3,
              ),
            if (d.pin(item.version).isNotEmpty)
              HermesListRow(
                icon: HIcons.push_pin_outlined,
                title: s.cphRowPin,
                value: d.pin(item.version),
              )
            else if (item.version.isNotEmpty)
              HermesListRow(
                icon: HIcons.sell_outlined,
                title: s.cphRowVersion,
                value: item.version,
              ),
            if (d.platforms.isNotEmpty)
              HermesListRow(
                icon: HIcons.devices_outlined,
                title: s.cphRowPlatforms,
                value: d.platforms.join(', '),
              ),
            if (d.requiresHermes.isNotEmpty)
              HermesListRow(
                icon: HIcons.tag_rounded,
                title: s.cphRowRequiresHermes,
                value: d.requiresHermes,
              ),
            if (item.category.isNotEmpty && item.category != 'mcp')
              HermesListRow(
                icon: HIcons.category_outlined,
                title: s.cphRowCategory,
                value: capabilityLabel(item.category),
              ),
          ],
        ),
        HermesSectionHeader(s.cphSecPermissions),
        HermesListGroup(
          children: [
            if (item.tools.isNotEmpty)
              HermesListRow(
                icon: HIcons.build_outlined,
                title: s.cphRowTools,
                subtitle: item.tools.join(', '),
                subtitleMaxLines: 4,
              ),
            if (d.hooks.isNotEmpty)
              HermesListRow(
                icon: HIcons.webhook_outlined,
                title: s.cphRowHooks,
                subtitle: d.hooks.join(', '),
                subtitleMaxLines: 4,
              ),
            if (d.middleware.isNotEmpty)
              HermesListRow(
                icon: HIcons.layers_outlined,
                title: s.cphRowMiddleware,
                subtitle: d.middleware.join(', '),
                subtitleMaxLines: 4,
              ),
            if (item.requirements.isNotEmpty)
              HermesListRow(
                icon: HIcons.key_outlined,
                title: s.cphRowRequires,
                subtitle: item.requirements.join(', '),
                subtitleMaxLines: 4,
              ),
            if (d.knownIssues.isNotEmpty)
              HermesListRow(
                icon: HIcons.warning_amber_rounded,
                title: s.cphRowKnownIssues,
                subtitle: d.knownIssues.join('\n'),
                subtitleMaxLines: 8,
              ),
            if (item.description == 'oauth')
              HermesListRow(
                icon: HIcons.lock_person_outlined,
                title: s.cphRowAuth,
                value: 'OAuth',
              ),
            if (item.tools.isEmpty &&
                item.requirements.isEmpty &&
                d.hooks.isEmpty &&
                d.middleware.isEmpty &&
                d.knownIssues.isEmpty &&
                item.description != 'oauth')
              HermesListRow(
                icon: HIcons.check_circle_outline_rounded,
                title: s.cphNoPermissions,
                muted: true,
              ),
          ],
        ),
        if (item.kind == CapabilityKind.mcp &&
            item.installed &&
            !widget.readOnly &&
            item.description == 'oauth') ...[
          const SizedBox(height: HermesSpace.x4),
          HermesListGroup(
            children: [
              HermesListRow(
                key: const ValueKey('cph-authorize-row'),
                icon: HIcons.lock_open_rounded,
                title: AdminIntegrationsCopy.of(context).authorize,
                onTap: _busy ? null : _authorizeMcp,
              ),
            ],
          ),
        ],
        if (_diagnostics &&
            item.kind == CapabilityKind.mcp &&
            item.installed &&
            _repo.supports(CapabilityFeature.mcpLogs) != false) ...[
          const SizedBox(height: HermesSpace.x4),
          HermesListGroup(
            children: [
              HermesListRow(
                key: const ValueKey('cph-logs-row'),
                icon: HIcons.article_outlined,
                title: s.cphLogsTitle,
                onTap: _openLogs,
              ),
            ],
          ),
        ],
        if (item.kind == CapabilityKind.skill &&
            item.installed &&
            !item.stateUnknown &&
            item.installedName.isNotEmpty &&
            _repo.supports(CapabilityFeature.skillContent) != false) ...[
          const SizedBox(height: HermesSpace.x4),
          HermesListGroup(
            children: [
              HermesListRow(
                key: const ValueKey('spp-row-skill-md'),
                icon: HIcons.description_outlined,
                title: s.sppViewSkillMd,
                onTap: _busy ? null : _openSkillMd,
              ),
            ],
          ),
        ],
        if (item.transport.isNotEmpty ||
            item.command.isNotEmpty ||
            item.url.isNotEmpty ||
            d.installUrl.isNotEmpty ||
            d.bootstrap.isNotEmpty ||
            d.authType.isNotEmpty ||
            skillRows) ...[
          HermesSectionHeader(s.cphSecTechnical),
          HermesListGroup(
            children: [
              if (runtime != null && runtime.tools > 0)
                HermesListRow(
                  icon: HIcons.build_outlined,
                  title: s.cphRowTools,
                  value: s.cphMcpToolCount(runtime.tools),
                ),
              if (item.transport.isNotEmpty)
                HermesListRow(
                  icon: HIcons.swap_horiz_rounded,
                  title: s.cphRowTransport,
                  value: item.transport,
                ),
              if (item.command.isNotEmpty)
                HermesListRow(
                  icon: HIcons.terminal_rounded,
                  title: s.cphRowCommand,
                  subtitle: sppSafeTarget(item.command),
                  subtitleMaxLines: 4,
                ),
              if (item.url.isNotEmpty)
                HermesListRow(
                  icon: HIcons.link_rounded,
                  title: s.cphRowUrl,
                  subtitle: sppSafeEndpoint(item.url),
                  subtitleMaxLines: 3,
                ),
              // Plain http inside a private network is not worth a row.
              if (item.kind == CapabilityKind.mcp &&
                  sppMcpUrlIsPublicCleartext(item.url))
                HermesListRow(
                  key: const ValueKey('spp-row-insecure'),
                  icon: HIcons.warning_amber_rounded,
                  iconColor: Theme.of(context).hermes.warning,
                  title: s.sppInsecureTitle,
                  subtitle: s.sppInsecurePublicBody,
                  subtitleMaxLines: 4,
                ),
              if (d.authType.isNotEmpty)
                HermesListRow(
                  icon: HIcons.lock_person_outlined,
                  title: s.cphRowAuthType,
                  value: d.authType,
                ),
              if (d.installUrl.isNotEmpty)
                HermesListRow(
                  icon: HIcons.cloud_download_outlined,
                  title: s.cphRowCloneFrom,
                  subtitle: sppSafeEndpoint(d.installUrl),
                  subtitleMaxLines: 3,
                ),
              if (d.installRef.isNotEmpty)
                HermesListRow(
                  icon: HIcons.call_split_rounded,
                  title: s.cphRowCloneRef,
                  value: d.installRef,
                ),
              if (d.bootstrap.isNotEmpty)
                HermesListRow(
                  icon: HIcons.terminal_rounded,
                  title: s.cphRowBootstrap,
                  subtitle: d.bootstrap.join('\n'),
                  subtitleMaxLines: 12,
                ),
              if (skillRows &&
                  _repo.supports(CapabilityFeature.skillPreview) == true)
                HermesListRow(
                  key: const ValueKey('cph-row-preview'),
                  icon: HIcons.description_outlined,
                  title: s.cphRowPreview,
                  onTap: _busy ? null : _showPreview,
                ),
              if (skillRows &&
                  _repo.supports(CapabilityFeature.skillScan) == true)
                HermesListRow(
                  key: const ValueKey('cph-row-scan'),
                  icon: HIcons.security_outlined,
                  title: s.cphRowScan,
                  onTap: _busy ? null : _showScan,
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// Mock v2 07, centre: the server's initial, name and live state; its
  /// address, type and header in one group; the tools the configuration
  /// names; «Quitar servidor» at the end. Switching it on or off, testing it
  /// and its docs stay in «…».
  Widget _buildServer(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final item = _item;
    final actions = capabilityActions(item, readOnly: widget.readOnly);
    final canRemove = actions.contains(CapabilityAction.remove);
    final secondary = [
      for (final action in actions)
        if (action != CapabilityAction.remove) action,
    ];
    final runtime = _runtime;
    final status = runtime == null
        ? capabilityDetailStatus(s, item)
        : mcpRuntimeStatusLabel(s, runtime.status);
    final oauth = item.description == 'oauth';
    final reason = widget.readOnly
        ? s.cphReadOnly
        : item.stateUnknown
        ? s.cphStateUnknownBody
        : null;

    return WorkSubpage(
      listKey: const ValueKey('cph-detail-list'),
      title: item.name,
      actions: [
        if (secondary.isNotEmpty)
          IconButton(
            key: _moreKey,
            tooltip: s.cphMore,
            icon: const Icon(HIcons.more_horiz_rounded),
            onPressed: _busy ? null : () => _openMore(secondary),
          ),
      ],
      children: [
        ConDetHeader(
          mark: ConDetInitial(item.name),
          name: item.name,
          status: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              HermesStatusText(
                key: const ValueKey('cph-detail-status'),
                label: status.label,
                tone: status.tone,
                meta: runtime != null && runtime.tools > 0
                    ? s.cphMcpToolCount(runtime.tools)
                    : null,
              ),
              if (widget.readOnly)
                HermesTag(
                  key: const ValueKey('cph-detail-readonly'),
                  label: s.cphReadOnlyTag,
                  tone: HermesStatusTone.neutral,
                  icon: HIcons.lock_outline_rounded,
                ),
            ],
          ),
        ),
        if (reason != null) ...[
          HermesInlineNotice(message: reason),
          const SizedBox(height: HermesPaneScale.gap),
        ],
        HermesListGroup(
          children: [
            if (item.url.isNotEmpty)
              HermesListRow(
                key: const ValueKey('con-det-address'),
                title: s.conDetMcpAddress,
                value: sppSafeEndpoint(item.url),
              ),
            if (item.command.isNotEmpty)
              HermesListRow(
                key: const ValueKey('con-det-command'),
                title: s.cphRowCommand,
                subtitle: sppSafeTarget(item.command),
                subtitleMaxLines: 4,
              ),
            if (item.transport.isNotEmpty)
              HermesListRow(
                key: const ValueKey('con-det-type'),
                title: s.conDetMcpType,
                value: item.transport.toUpperCase(),
              ),
            // The server says only that an Authorization header is set
            // (`auth: header`); its value never reaches the phone.
            if (item.disclosure.authType == 'header')
              HermesListRow(
                key: const ValueKey('con-det-header'),
                title: s.conDetMcpHeader,
                value: 'Authorization $sppMask',
              ),
            if (oauth) HermesListRow(title: s.cphRowAuth, value: 'OAuth'),
            // A plugin's server leaves with its plugin: why there is no
            // «Quitar servidor».
            if (item.source == 'plugin')
              HermesListRow(
                key: const ValueKey('con-det-source'),
                title: s.cphRowSource,
                value: capabilityLabel(item.source),
              ),
            // Plain http inside a private network is not worth a row.
            if (sppMcpUrlIsPublicCleartext(item.url))
              HermesListRow(
                key: const ValueKey('spp-row-insecure'),
                icon: HIcons.warning_amber_rounded,
                iconColor: colors.warning,
                title: s.sppInsecureTitle,
                subtitle: s.sppInsecurePublicBody,
                subtitleMaxLines: 4,
              ),
            if (oauth && !widget.readOnly)
              HermesListRow(
                key: const ValueKey('cph-authorize-row'),
                title: AdminIntegrationsCopy.of(context).authorize,
                onTap: _busy ? null : _authorizeMcp,
              ),
            if (_diagnostics &&
                _repo.supports(CapabilityFeature.mcpLogs) != false)
              HermesListRow(
                key: const ValueKey('cph-logs-row'),
                title: s.conDetMcpViewLog,
                onTap: _openLogs,
              ),
          ],
        ),
        // The tools the configuration names. Console has no way to switch
        // one of them yet, so they are listed without a switch.
        if (item.tools.isNotEmpty) ...[
          HermesSectionHeader(s.cphRowTools),
          HermesListGroup(
            children: [
              for (final tool in item.tools)
                HermesListRow(key: ValueKey('con-det-tool-$tool'), title: tool),
            ],
          ),
        ],
        if (canRemove) ...[
          const SizedBox(height: HermesSpace.x5),
          OutlinedButton(
            key: const ValueKey('con-det-remove'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(HermesSpace.tap),
              foregroundColor: colors.error,
              side: BorderSide(color: colors.error.withValues(alpha: .45)),
              shape: const StadiumBorder(),
              // The theme's family (a bare style drops it), at a row's size.
              textStyle:
                  (Theme.of(context).textTheme.labelLarge ?? const TextStyle())
                      .copyWith(
                        fontSize: HermesType.bodySize,
                        fontWeight: FontWeight.w600,
                      ),
            ),
            onPressed: _busy ? null : () => _run(CapabilityAction.remove),
            child: Text(s.conDetMcpRemove),
          ),
        ],
      ],
    );
  }
}

final class _Outcome {
  final String message;
  final bool ok;
  final CapabilityItem? next;
  final PluginMutationResult? consent;
  final bool changed;
  final List<String> missingEnv;

  /// The server saved the change but wants a restart to apply it.
  final bool restart;

  const _Outcome({
    required this.message,
    this.next,
    this.missingEnv = const [],
    this.restart = false,
  }) : ok = true,
       consent = null,
       changed = true;

  const _Outcome.message(this.message, {this.ok = true})
    : next = null,
      restart = false,
      missingEnv = const [],
      consent = null,
      changed = false;

  const _Outcome.consent(PluginMutationResult result)
    : message = '',
      ok = true,
      next = null,
      restart = false,
      missingEnv = const [],
      consent = result,
      changed = false;
}
