// «Continuar tras reinicio» (L5, el propietario 04-dic; T3's «Continue after
// restart»), the app's part only: when a thread is reopened and an agent's
// last turn was cut with nobody stopping it
// ([AgentThreadController.cutTurn]: a restart, or the server's turn time
// limit; the app cannot tell, so its words name no cause), the app asks
// the agent to go on.
// With the setting on, once per cut turn, by itself; off (the default: it
// sends a message and spends quota in the owner's name), a «Continuar» row
// under the turn. Never on a read-only connection or a thread being read.
//
// The plugin's part (saying a turn was cut by a restart, and going on
// without the app) needs the owner's leave: it is in the lane's report.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/content.dart' show HermesToggleRow;
import '../../../design/hicons.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import 'work_actions.dart' show showWorkError;
import 'work_scope.dart';

/// The setting and the turns already asked to go on, kept on the phone.
abstract final class WorkResumePrefs {
  static const String enabledKey = 'work_resume_after_restart_v1';
  static const String doneKey = 'work_resume_after_restart_done_v1';

  /// The cut turns remembered (the newest).
  static const int remembered = 200;

  static Future<bool> enabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(enabledKey) ?? false;
    } on Object {
      return false;
    }
  }

  static Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value) {
      await prefs.setBool(enabledKey, true);
    } else {
      await prefs.remove(enabledKey);
    }
  }

  /// Takes the cut turn [seq] of [session]: true only the first time, so
  /// a reopened thread never asks twice.
  static Future<bool> claim(String session, int seq) async {
    final prefs = await SharedPreferences.getInstance();
    final id = '$session:$seq';
    final done = prefs.getStringList(doneKey) ?? const <String>[];
    if (done.contains(id)) return false;
    final kept = [...done, id];
    await prefs.setStringList(
      doneKey,
      kept.length > remembered
          ? kept.sublist(kept.length - remembered)
          : kept,
    );
    return true;
  }
}

/// Under an agent's last turn when it was cut: «Este turno se cortó ·
/// Continuar»; with the setting on, it asks by itself once.
class WorkResumeRow extends StatefulWidget {
  const WorkResumeRow({
    required this.scope,
    required this.session,
    required this.seq,
    super.key,
  });

  final WorkScope scope;
  final String session;

  /// The cut turn's `turn.start`.
  final int seq;

  @override
  State<WorkResumeRow> createState() => _WorkResumeRowState();
}

class _WorkResumeRowState extends State<WorkResumeRow> {
  bool _sending = false;

  /// Asked once already from this row: the cut clears when the agent's
  /// copy of the message comes back; until then a tap sends nothing.
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    if (!widget.scope.readOnly) unawaited(_auto());
  }

  Future<void> _auto() async {
    if (!await WorkResumePrefs.enabled()) return;
    if (!mounted || widget.scope.readOnly) return;
    if (!await WorkResumePrefs.claim(widget.session, widget.seq)) return;
    if (mounted) await _send();
  }

  Future<void> _continue() async {
    await WorkResumePrefs.claim(widget.session, widget.seq);
    await _send();
  }

  Future<void> _send() async {
    if (_sending || _sent || !mounted) return;
    final text = Strings.of(context).l5ResumeMessage;
    setState(() => _sending = true);
    try {
      await widget.scope.controller.send(
        text,
        session: widget.session,
        now: true,
      );
      _sent = true;
    } on Object catch (error) {
      if (mounted) showWorkError(context, error);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.scope.readOnly) return const SizedBox.shrink();
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HermesSpace.x1),
      child: Row(
        children: [
          Icon(
            HIcons.restart_alt_rounded,
            size: HermesSpace.x4,
            color: colors.textSecondary,
          ),
          const SizedBox(width: HermesSpace.x2),
          Expanded(
            child: Text(
              s.l5ResumeNotice,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
          ),
          TextButton(
            key: ValueKey('work-resume-action-${widget.session}'),
            style: TextButton.styleFrom(
              minimumSize: const Size(HermesSpace.tap, HermesSpace.tap),
            ),
            onPressed: _sending || _sent ? null : () => unawaited(_continue()),
            child: Text(s.l5ResumeAction),
          ),
        ],
      ),
    );
  }
}

/// The row of Settings → «Chat y hilos».
class WorkResumeAfterRestartSetting extends StatefulWidget {
  const WorkResumeAfterRestartSetting({super.key});

  @override
  State<WorkResumeAfterRestartSetting> createState() =>
      _WorkResumeAfterRestartSettingState();
}

class _WorkResumeAfterRestartSettingState
    extends State<WorkResumeAfterRestartSetting> {
  bool _on = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      WorkResumePrefs.enabled().then((on) {
        if (mounted && on != _on) setState(() => _on = on);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    // As the other rows of Settings (a ListTile would sit under the
    // group's fill, its ink hidden).
    return HermesToggleRow(
      key: const ValueKey('settings-work-resume-after-restart'),
      icon: HIcons.restart_alt_rounded,
      title: s.l5ResumeSettingTitle,
      subtitle: s.l5ResumeSettingBody,
      value: _on,
      onChanged: (on) {
        setState(() => _on = on);
        unawaited(WorkResumePrefs.setEnabled(on));
      },
    );
  }
}
