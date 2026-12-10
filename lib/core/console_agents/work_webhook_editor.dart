// «Edit» of a webhook that keeps its secret: the Console Agents plugin's
// `webhooks.update` (PROTOCOL §10.19, word `webhooks_update`). Hermes' own
// routes can only re-create a webhook, which mints a new secret; the plugin
// edits it in place with Hermes' store functions. Reached over the shared
// feed of the server, so it is the same socket every Hilos screen uses.
library;

import 'dart:async';

import '../models/admin_integrations.dart';
import '../models/connection.dart';
import 'console_agents_errors.dart';
import 'console_agents_hub.dart';
import 'console_agents_work_client.dart';
import 'console_agents_work_models.dart';
import 'work_feed.dart';

class ConsoleAgentsWebhookEditor implements HermesWebhookEditor {
  ConsoleAgentsWebhookEditor(
    this.connection, {
    required this.profile,
    this.hub,
    this.readyTimeout = const Duration(seconds: 8),
  });

  final SavedConnection connection;

  /// The profile whose webhooks the screen shows; always named, so a server
  /// with several profiles never edits another one's.
  final String profile;
  final ConsoleAgentsHub? hub;
  final Duration readyTimeout;

  /// Runs [action] on the server's shared feed once it has been read; null
  /// when it has no Hilos (or cannot be reached). The feed is given back
  /// after each call (it lingers for the next screen), so nothing outlives
  /// the screen that asked.
  Future<T?> _withFeed<T>(Future<T> Function(WorkFeed feed) action) async {
    if (connection.readOnly || connection.sshGateway) return null;
    final feed = WorkFeed.acquire(
      connection,
      hub: hub ?? ConsoleAgentsHub.instance,
    );
    try {
      if (feed.state == WorkFeedState.loading) {
        final done = Completer<void>();
        void listener() {
          if (feed.state != WorkFeedState.loading && !done.isCompleted) {
            done.complete();
          }
        }

        feed.addListener(listener);
        try {
          await done.future.timeout(readyTimeout, onTimeout: () {});
        } finally {
          feed.removeListener(listener);
        }
      }
      if (feed.state != WorkFeedState.ready) return null;
      return await action(feed);
    } finally {
      feed.release();
    }
  }

  @override
  Future<bool> keepsSecret() async {
    try {
      return await _withFeed(
            (feed) async => feed.supports(WorkFeature.webhooksUpdate),
          ) ??
          false;
    } on Object {
      return false;
    }
  }

  @override
  Future<WebhookRoute> updateWebhook(
    String name,
    Map<String, dynamic> changes,
  ) async {
    try {
      final row = await _withFeed((feed) async {
        if (!feed.supports(WorkFeature.webhooksUpdate)) return null;
        return feed.run(
          (client) => client.updateWebhook(
            profile: profile.trim().isEmpty ? 'default' : profile.trim(),
            name: name,
            changes: changes,
          ),
        );
      });
      if (row == null) throw const WebhookEditRefused('');
      return WebhookRoute.fromJson(row);
    } on ConsoleAgentsRpcException catch (error) {
      throw switch (error.reason) {
        ConsoleAgentsRpcReason.busy => const WebhookEditConflict(),
        ConsoleAgentsRpcReason.notFound => WebhookEditRefused(
          error.message,
          gone: true,
        ),
        _ => WebhookEditRefused(error.message),
      };
    } on FormatException {
      throw const WebhookEditRefused('');
    }
  }
}
