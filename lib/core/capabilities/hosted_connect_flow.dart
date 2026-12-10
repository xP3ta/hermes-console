// «Conectar» of a Nous managed app (Desktop `useHostedActions` /
// `startConnect`): nothing connects without the owner's yes; the sign-in
// page opens in the browser, the operation is asked about until it settles,
// and «Dejar de esperar» gives it up. Moved here unchanged from the «Apps y
// servicios» screen of Hilos, which «Conectores» replaces.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../console_agents/ui/work/work_connections_screen.dart'
    show openWorkWebPage, workLoginPoll;
import '../feedback/feedback_policy.dart';
import '../widgets/hermes_premium_ui.dart' show showHermesConfirmDialog;
import 'capabilities_repository.dart';
import 'capability_models.dart';

typedef HostedPending = ({String slug, String name, String opId, Uri? url});

class HostedConnectFlow extends ChangeNotifier {
  HostedConnectFlow({
    required this.repository,
    required this.reload,
    required this.isConnected,
  });

  final CapabilitiesRepository repository;

  /// Reads the page again; the settled state is what the server lists then.
  final Future<void> Function() reload;
  final bool Function(String slug) isConnected;

  HostedPending? _pending;
  Timer? _timer;
  bool _asking = false;
  bool _connecting = false;
  bool _disposed = false;

  /// The connect that is waiting for the browser, if any.
  HostedPending? get pending => _pending;

  /// The slug a request is in flight for.
  String? busySlug;

  bool get busy => _connecting || _pending != null;

  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  /// [reconnect]: the app had an account that expired or failed.
  Future<void> connect(
    BuildContext context, {
    required String slug,
    required String name,
    bool reconnect = false,
  }) async {
    if (busy) return;
    final s = Strings.of(context);
    final feedback = AppFeedback.of(context);
    final sure = await showHermesConfirmDialog(
      context: context,
      title: s.hilConnectApp(name),
      message: s.hilConnectAppBody(name),
      confirmLabel: s.hilConnect,
      cancelLabel: s.commonCancel,
    );
    if (!sure || _disposed) return;
    _set(() {
      _connecting = true;
      busySlug = slug;
    });
    try {
      final operation = await repository.connectAccount(
        slug,
        reconnect: reconnect,
      );
      if (_disposed) return;
      if (operation.settled) {
        await _settle(feedback, s, slug, name);
        return;
      }
      _set(
        () => _pending = (
          slug: slug,
          name: name,
          opId: operation.opId,
          url: operation.connectUrl,
        ),
      );
      final url = operation.connectUrl;
      if (url != null) await openWorkWebPage(url.toString());
      _schedule(feedback, s);
    } on Object {
      if (!_disposed) {
        feedback.notify(FeedbackKind.error, s.hilConnectNot(name));
      }
    } finally {
      _set(() {
        _connecting = false;
        busySlug = null;
      });
    }
  }

  void _schedule(FeedbackSink feedback, Strings s) {
    _timer?.cancel();
    if (_pending == null || _disposed) return;
    _timer = Timer(workLoginPoll, () => _ask(feedback, s));
  }

  Future<void> _ask(FeedbackSink feedback, Strings s) async {
    final pending = _pending;
    if (pending == null || _asking || _disposed) return;
    _asking = true;
    try {
      final operation = await repository.operationStatus(pending.opId);
      if (_disposed || _pending?.opId != pending.opId) return;
      final url = operation.connectUrl;
      if (operation.settled) {
        await _settle(feedback, s, pending.slug, pending.name);
        return;
      }
      if (url != null && pending.url == null) {
        _set(
          () => _pending = (
            slug: pending.slug,
            name: pending.name,
            opId: pending.opId,
            url: url,
          ),
        );
        await openWorkWebPage(url.toString());
      }
    } on Object {
      // Asked again below; «Dejar de esperar» ends it.
    } finally {
      _asking = false;
    }
    _schedule(feedback, s);
  }

  Future<void> _settle(
    FeedbackSink feedback,
    Strings s,
    String slug,
    String name,
  ) async {
    _timer?.cancel();
    _set(() => _pending = null);
    await reload();
    if (_disposed) return;
    // What the server lists now, not what the operation said.
    feedback.notify(
      FeedbackKind.routine,
      isConnected(slug) ? s.hilConnectDone(name) : s.hilConnectNot(name),
    );
  }

  /// The browser leg is done: ask the server to read the accounts now.
  Future<void> finishedInBrowser(BuildContext context) async {
    final pending = _pending;
    if (pending == null) return;
    final s = Strings.of(context);
    final feedback = AppFeedback.of(context);
    try {
      await repository.wakeOperation(pending.opId);
    } on Object {
      // The next poll reads it anyway.
    }
    await _ask(feedback, s);
  }

  Future<void> stopWaiting() async {
    final pending = _pending;
    if (pending == null) return;
    _timer?.cancel();
    _set(() => _pending = null);
    try {
      await repository.abandonOperation(pending.opId);
    } on Object {
      // The server settles it by itself later.
    }
    if (!_disposed) await reload();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// Whether [snapshot] lists [slug] as connected.
bool hostedConnected(HostedConnectorsSnapshot? snapshot, String slug) =>
    snapshot?.connectors.any((a) => a.slug == slug && a.connected) ?? false;
