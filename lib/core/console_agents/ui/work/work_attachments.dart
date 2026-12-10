// Images and files attached to a message of a thread (PROTOCOL §10.19, word
// `work_attachments`). Each file: `attachments.prepare {name, size}` gives an
// id and where Hermes takes the bytes; the app uploads them with Hermes' own
// route ([uploadWorkAttachment]); the message then carries the ids
// (`work.send {attachments}`). Removing a chip before sending is
// `attachments.drop`. An id is spent only by a message the plugin accepts, so
// a refused message keeps its chips.
//
// The chips are the app's own ([AttachmentDraft] and the composer's
// [ConsoleAttachmentPreviewStrip]); picking uses the same pickers as a room
// (camera, photos, files). An image is copied into the app's private folder
// while it is a chip; that copy is deleted when the chip is removed, when the
// message goes and when the composer closes, as rooms and chat do (security
// review finding 12). Before that, a small thumbnail of an uploaded image is
// kept ([WorkSentAttachments], bounded, in its own private folder) so the
// sent message still shows it.
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../../models/attachment_draft.dart';
import '../../../services/attachment_uploader.dart';
import '../../../widgets/attachment_source_sheet.dart';
import '../../../work_hermes/work_upload.dart';
import '../../console_agents_errors.dart';
import '../../console_agents_work_client.dart';
import '../../work_feed.dart';
import 'work_sent_attachments.dart';

/// Why a chip did not go up (or why the message's attachments were refused).
enum WorkAttachmentProblem {
  /// Over 100 MiB (`too_large`, or 413 from Hermes).
  tooLarge,

  /// More than 10 in one message.
  tooMany,

  /// 200 waiting on the server (`limit`).
  serverFull,

  /// The id is used, removed, older than a day or never uploaded
  /// (`not_found` on send): upload it again.
  expired,

  /// Not a regular file, or Hermes refused the write (`refused`, 403).
  refused,

  /// The copy could not reach the thread's SSH computer.
  hostUnreachable,

  /// The file on the phone cannot be read any more.
  unreadable,

  /// No network or the server failed.
  failed,
}

/// Picks files from [source] with the app's pickers. Null when nothing was
/// picked.
typedef WorkAttachmentPicker =
    Future<List<({String path, String name, bool image})>?> Function(
      AttachmentSourceChoice source,
    );

/// Test seam: what the pickers return.
@visibleForTesting
WorkAttachmentPicker? debugWorkAttachmentPicker;

/// Test seam: how a chip's private copy is deleted.
@visibleForTesting
Future<void> Function(AttachmentDraft chip)? debugWorkAttachmentDelete;

/// The pickers of a room (`room_screen.dart` `_pick`), without its size caps:
/// a thread takes files up to 100 MiB and any kind (an agent may need a
/// script or a binary to look at).
Future<List<({String path, String name, bool image})>?> pickWorkAttachments(
  AttachmentSourceChoice source,
) async {
  final override = debugWorkAttachmentPicker;
  if (override != null) return override(source);
  switch (source) {
    case AttachmentSourceChoice.camera:
    case AttachmentSourceChoice.photos:
      final picker = ImagePicker();
      final files = source == AttachmentSourceChoice.camera
          ? [
              ?await picker.pickImage(
                source: ImageSource.camera,
                imageQuality: 90,
              ),
            ]
          : await picker.pickMultiImage(imageQuality: 95);
      return [for (final f in files) (path: f.path, name: f.name, image: true)];
    case AttachmentSourceChoice.files:
      final result = await FilePicker.platform.pickFiles(allowMultiple: true);
      return [
        for (final f in result?.files ?? const <PlatformFile>[])
          if (f.path != null)
            (path: f.path!, name: f.name, image: _isImageName(f.name)),
      ];
  }
}

bool _isImageName(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return const {'png', 'jpg', 'jpeg', 'gif', 'webp', 'heic'}.contains(ext);
}

String _mime(String name, bool image) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'heic' => 'image/heic',
    'pdf' => 'application/pdf',
    'txt' || 'md' || 'log' => 'text/plain',
    'json' => 'application/json',
    _ => image ? 'image/jpeg' : 'application/octet-stream',
  };
}

/// The chips of one composer, and their uploads.
class WorkAttachmentsController extends ChangeNotifier {
  WorkAttachmentsController({required this.feed});

  final WorkFeed feed;

  /// §10.19: 10 per message, 100 MiB each.
  static const int maxPerMessage = 10;
  static const int maxBytes = 100 * 1024 * 1024;

  final List<AttachmentDraft> _chips = [];
  final Map<String, String> _ids = {};
  final Map<String, WorkAttachmentProblem> _problems = {};

  /// The thumbnail being made of each uploaded image, by chip: its private
  /// copy is deleted only after it was read.
  final Map<String, Future<void>> _thumbnails = {};
  bool _disposed = false;

  List<AttachmentDraft> get chips => List.unmodifiable(_chips);
  bool get isEmpty => _chips.isEmpty;

  /// The server takes attachments (`work_attachments`).
  bool get available => feed.supports('work_attachments') && !feed.readOnly;

  /// Every chip is up and can go with the message.
  bool get ready =>
      _chips.isNotEmpty &&
      _chips.every((c) => c.uploadState == AttachmentUploadState.attached);

  bool get uploading =>
      _chips.any((c) => c.uploadState == AttachmentUploadState.uploading);

  bool get hasErrors =>
      _chips.any((c) => c.uploadState == AttachmentUploadState.error);

  /// The ids to send, in the order shown.
  List<String> get ids => [for (final chip in _chips) ?_ids[chip.localId]];

  WorkAttachmentProblem? problemOf(String localId) => _problems[localId];

  /// Adds what was picked and starts its uploads. Returns the first reason a
  /// file was left out (too big, too many), if any.
  Future<WorkAttachmentProblem?> add(
    List<({String path, String name, bool image})> picked,
  ) async {
    WorkAttachmentProblem? left;
    for (final f in picked) {
      if (_chips.length >= maxPerMessage) {
        left ??= WorkAttachmentProblem.tooMany;
        break;
      }
      int size;
      try {
        size = await File(f.path).length();
      } on Object {
        left ??= WorkAttachmentProblem.unreadable;
        continue;
      }
      if (size <= 0) {
        left ??= WorkAttachmentProblem.unreadable;
        continue;
      }
      if (size > maxBytes) {
        left ??= WorkAttachmentProblem.tooLarge;
        continue;
      }
      var draft = AttachmentDraft(
        localId: const Uuid().v4(),
        type: f.image ? AttachmentType.image : AttachmentType.document,
        name: f.name,
        mimeType: _mime(f.name, f.image),
        sizeBytes: size,
        localPath: f.path,
      );
      // An image is copied into the app's own folder while it is a chip (the
      // picker's cache may go before it is uploaded). Other files go up from
      // where the picker left them, without a second copy.
      if (f.image) {
        draft =
            await AttachmentUploader.materializeForDraft(
              draft,
              itemLimit: maxBytes,
            ) ??
            draft;
      }
      if (_disposed) {
        unawaited(_deleteCopy(draft));
        return left;
      }
      _chips.add(draft);
      notifyListeners();
      unawaited(_upload(draft.localId));
    }
    return left;
  }

  /// Uploads chip [localId] again (after a failure, or with a spent id).
  Future<void> retry(String localId) => _upload(localId);

  Future<void> _upload(String localId) async {
    final index = _chips.indexWhere((c) => c.localId == localId);
    if (index < 0) return;
    final draft = _chips[index];
    final client = feed.client;
    _problems.remove(localId);
    _ids.remove(localId);
    _set(
      localId,
      (c) => c.copyWith(
        uploadState: AttachmentUploadState.uploading,
        attempt: c.attempt + 1,
        errorKind: null,
      ),
    );
    try {
      if (client == null) {
        throw const ConsoleAgentsException(
          ConsoleAgentsFailureKind.unreachable,
        );
      }
      if (!await File(draft.localPath).exists()) {
        throw const FileSystemException('gone');
      }
      final slot = await client.prepareAttachment(draft.name, draft.sizeBytes);
      if (_disposed || !_has(localId)) {
        unawaited(_drop(slot.id));
        return;
      }
      final cap = slot.maxBytes;
      if (cap != null && draft.sizeBytes > cap) {
        unawaited(_drop(slot.id));
        throw const _Problem(WorkAttachmentProblem.tooLarge);
      }
      await uploadWorkAttachment(
        feed.connection,
        slot,
        localPath: draft.localPath,
        filename: draft.name,
      );
      if (_disposed || !_has(localId)) {
        unawaited(_drop(slot.id));
        return;
      }
      _ids[localId] = slot.id;
      if (draft.isImage) {
        _thumbnails[localId] = WorkSentAttachments.instance.rememberThumbnail(
          slot.id,
          draft.localPath,
        );
      }
      _set(
        localId,
        (c) => c.copyWith(
          uploadState: AttachmentUploadState.attached,
          remoteRef: slot.id,
        ),
      );
    } on Object catch (error) {
      if (_disposed || !_has(localId)) return;
      _problems[localId] = problemFor(error);
      _set(
        localId,
        (c) => c.copyWith(
          uploadState: AttachmentUploadState.error,
          errorKind: AttachmentErrorKind.transport,
        ),
      );
    }
  }

  /// Removes chip [localId]; an id already given goes back to the server.
  void remove(String localId) {
    final index = _chips.indexWhere((c) => c.localId == localId);
    if (index < 0) return;
    final chip = _chips.removeAt(index);
    _problems.remove(localId);
    final id = _ids.remove(localId);
    if (id != null) unawaited(_drop(id));
    unawaited(_deleteCopy(chip));
    notifyListeners();
  }

  /// The message went: its ids are spent, and the private copies go.
  void sent() {
    for (final chip in _chips) {
      unawaited(_deleteCopy(chip));
    }
    _chips.clear();
    _ids.clear();
    _problems.clear();
    notifyListeners();
  }

  /// The message was refused because an id is no longer valid: every chip
  /// must go up again.
  void expire() {
    for (final chip in List.of(_chips)) {
      _ids.remove(chip.localId);
      _problems[chip.localId] = WorkAttachmentProblem.expired;
      _set(
        chip.localId,
        (c) => c.copyWith(
          uploadState: AttachmentUploadState.error,
          remoteRef: null,
        ),
      );
    }
  }

  Future<void> _drop(String id) async {
    try {
      await feed.client?.dropAttachment(id);
    } on Object {
      // It goes away on its own within a day.
    }
  }

  /// Deletes [chip]'s private copy, if it is one (a file the picker left
  /// elsewhere is never touched: [AttachmentUploader.deletePrivateDraftCopy]
  /// fails closed).
  Future<void> _deleteCopy(AttachmentDraft chip) async {
    // The thumbnail reads the copy first.
    await _thumbnails.remove(chip.localId);
    final delete = debugWorkAttachmentDelete;
    if (delete != null) {
      await delete(chip);
      return;
    }
    await AttachmentUploader.deletePrivateDraftCopy(chip);
  }

  bool _has(String localId) => _chips.any((c) => c.localId == localId);

  void _set(String localId, AttachmentDraft Function(AttachmentDraft) change) {
    final index = _chips.indexWhere((c) => c.localId == localId);
    if (index < 0 || _disposed) return;
    _chips[index] = change(_chips[index]);
    notifyListeners();
  }

  /// What [error] means for an attachment.
  @visibleForTesting
  static WorkAttachmentProblem problemFor(Object error) => switch (error) {
    _Problem(:final problem) => problem,
    FileSystemException() => WorkAttachmentProblem.unreadable,
    WorkUploadRejected(statusCode: 413) => WorkAttachmentProblem.tooLarge,
    WorkUploadRejected(statusCode: 403) => WorkAttachmentProblem.refused,
    WorkUploadRouteRefused() => WorkAttachmentProblem.refused,
    ConsoleAgentsRpcException(:final reason) => switch (reason) {
      ConsoleAgentsRpcReason.tooLarge => WorkAttachmentProblem.tooLarge,
      ConsoleAgentsRpcReason.limit => WorkAttachmentProblem.serverFull,
      ConsoleAgentsRpcReason.notFound => WorkAttachmentProblem.expired,
      ConsoleAgentsRpcReason.refused => WorkAttachmentProblem.refused,
      ConsoleAgentsRpcReason.hostUnreachable =>
        WorkAttachmentProblem.hostUnreachable,
      _ => WorkAttachmentProblem.failed,
    },
    _ => WorkAttachmentProblem.failed,
  };

  @override
  void dispose() {
    _disposed = true;
    // Chips never sent go back to the server, and their copies go.
    for (final id in _ids.values) {
      unawaited(_drop(id));
    }
    _ids.clear();
    for (final chip in _chips) {
      unawaited(_deleteCopy(chip));
    }
    _chips.clear();
    super.dispose();
  }
}

final class _Problem implements Exception {
  const _Problem(this.problem);
  final WorkAttachmentProblem problem;
}
