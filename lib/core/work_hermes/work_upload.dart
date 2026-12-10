// The bytes of a thread's attachment go up with Hermes' own route (PROTOCOL
// §10.19): `POST /api/files/upload-stream`, multipart, with the dashboard
// sign-in the app already uses, to the path `attachments.prepare` gave. The
// call is the one the app's file browser already makes
// ([DashboardClient.apiPostMultipartFile]): it streams from the file, so a
// 100 MiB file is never held in memory, and never goes through base64.
//
// What talks to Hermes stays out of `console_agents/` (a project test).
library;

import 'package:flutter/foundation.dart';

import '../console_agents/console_agents_work_models.dart'
    show WorkAttachmentSlot;
import '../models/connection.dart';
import '../services/connection_manager.dart'
    show DashboardClient, DashboardHttpException;

/// Uploads [localPath] for [slot].
typedef WorkAttachmentUploader =
    Future<void> Function(
      SavedConnection connection,
      WorkAttachmentSlot slot, {
      required String localPath,
      required String filename,
    });

/// Test seam: what an upload does.
@visibleForTesting
WorkAttachmentUploader? debugWorkAttachmentUploader;

/// The only route the plugin may send the bytes to: Hermes' upload. A plugin
/// that named another one is refused, so it can never redirect a file.
const String workUploadRoute = '/api/files/upload-stream';

/// A 100 MiB file over a slow phone link: the whole send may take this long.
const Duration workUploadTimeout = Duration(minutes: 30);

/// Hermes answered the upload with [statusCode] (413: too large; 403: it
/// refused the path or the name). Only the code: the body is not shown.
final class WorkUploadRejected implements Exception {
  const WorkUploadRejected(this.statusCode);
  final int statusCode;
  @override
  String toString() => 'WorkUploadRejected($statusCode)';
}

/// The route of [slot] is not Hermes' upload.
final class WorkUploadRouteRefused implements Exception {
  const WorkUploadRouteRefused();
  @override
  String toString() => 'WorkUploadRouteRefused';
}

Future<void> uploadWorkAttachment(
  SavedConnection connection,
  WorkAttachmentSlot slot, {
  required String localPath,
  required String filename,
}) async {
  final override = debugWorkAttachmentUploader;
  if (override != null) {
    return override(connection, slot, localPath: localPath, filename: filename);
  }
  if (slot.route != workUploadRoute) throw const WorkUploadRouteRefused();
  final dashboard = DashboardClient.lazy(connection);
  try {
    await dashboard.apiPostMultipartFile(
      'files/upload-stream',
      fieldName: slot.fileField,
      filePath: localPath,
      filename: filename,
      fields: slot.fields,
      timeout: workUploadTimeout,
    );
  } on DashboardHttpException catch (error) {
    throw WorkUploadRejected(error.statusCode);
  } finally {
    dashboard.close();
  }
}
