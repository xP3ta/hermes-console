// What a message written while a thread's agent works does (mock
// v2/01-compositor-steer): «Steer» corrects the turn in progress (the
// default), «Cola» keeps it over the box until the turn ends, from where it
// can still go as steer or be dropped.
//
// A setting of Console's own, kept on the phone: the server's
// `display.busy_input_mode` (busy_input_mode.dart) belongs to a Hermes
// profile's chat, and a thread's agent is a session of the agents plugin, not
// a profile, so it cannot be read from there.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../design/tokens.dart' show HermesSpace, HermesType;
import '../../../theme/app_theme.dart';
import '../../../widgets/hermes_premium_ui.dart' show HermesSegment;
import 'work_chrome.dart' show WorkSegmented;

enum WorkBusyInput { steer, queue }

/// The owner's choice, read once from [SharedPreferences] on first use.
class WorkBusyInputPrefs extends ChangeNotifier {
  WorkBusyInputPrefs._() {
    unawaited(_load());
  }

  static const String key = 'work_busy_input_v1';

  static WorkBusyInputPrefs? _shared;
  static WorkBusyInputPrefs get shared => _shared ??= WorkBusyInputPrefs._();

  /// Forgets the shared instance: the next [shared] reads the store again.
  @visibleForTesting
  static void debugReset() => _shared = null;

  WorkBusyInput _mode = WorkBusyInput.steer;
  bool _changed = false;
  bool _loaded = false;

  WorkBusyInput get mode => _mode;

  /// Done once the saved choice has been read. Until then each call reads
  /// the store again (cheap: it is cached), so a read that never finished
  /// (an isolate's earlier zone, in tests) never holds a message back.
  Future<void> get ready => _loaded ? Future<void>.value() : _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // A choice made while the store was being read wins.
      if (_loaded) return;
      _loaded = true;
      if (_changed) return;
      final saved = prefs.getString(key) == WorkBusyInput.queue.name
          ? WorkBusyInput.queue
          : WorkBusyInput.steer;
      if (saved == _mode) return;
      _mode = saved;
      notifyListeners();
    } on Object {
      // Unreadable: the default (steer) stays.
    }
  }

  Future<void> setMode(WorkBusyInput mode) async {
    _changed = true;
    if (mode == _mode) return;
    _mode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (mode == WorkBusyInput.steer) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, mode.name);
    }
  }
}

/// The row of Settings → «Chat y hilos»: the title, «Steer | Cola» at its
/// end and what each does under it.
class WorkBusyInputSetting extends StatelessWidget {
  const WorkBusyInputSetting({super.key});

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).hermes;
    final prefs = WorkBusyInputPrefs.shared;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => Padding(
        key: const ValueKey('settings-work-busy-input'),
        padding: const EdgeInsets.symmetric(
          horizontal: HermesSpace.rowH,
          vertical: HermesSpace.x3,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.hilCmpBusyTitle,
                    style: HermesType.text.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: HermesSpace.x3),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 176),
                  child: WorkSegmented<WorkBusyInput>(
                    key: const ValueKey('work-busy-input'),
                    value: prefs.mode,
                    onChanged: (mode) => unawaited(prefs.setMode(mode)),
                    segments: [
                      HermesSegment(
                        key: const ValueKey('work-busy-input-steer'),
                        value: WorkBusyInput.steer,
                        label: s.hilCmpSteer,
                      ),
                      HermesSegment(
                        key: const ValueKey('work-busy-input-queue'),
                        value: WorkBusyInput.queue,
                        label: s.hilCmpQueue,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: HermesSpace.x2),
            Text(
              s.hilCmpBusyBody,
              style: HermesType.support.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
