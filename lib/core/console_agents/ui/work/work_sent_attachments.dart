// What this app attached to a thread's messages (PROTOCOL §10.19): the echo
// (`user.message.attachments`) carries only the name, size and kind, never the
// bytes, and the plugin has no way to read them back. So the app keeps, by
// attachment id, a small thumbnail of each image it sent: 256 × 256, centred
// crop, PNG ([ProfileImageNormalizer], the avatar's normaliser), in its own
// private folder. The full private copy of the image is deleted once the
// message goes (security review finding 12); only the thumbnail stays.
//
// Bounded: at most [WorkSentAttachments.capacity] thumbnails and
// [WorkSentAttachments.maxBytes] in all, the oldest leave first and their
// files are deleted. The index lives in memory, so [WorkSentAttachments.sweep]
// at the app's start (or else the first thumbnail of a run) deletes whatever
// an earlier run left in the folder (security review r2, R2-6).
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../../services/profile_image_normalizer.dart';

/// Test seam: where thumbnails are kept.
@visibleForTesting
Future<Directory> Function()? debugWorkThumbnailFolder;

/// Test seam: how an image's bytes become a thumbnail (null: none).
@visibleForTesting
Future<Uint8List?> Function(Uint8List image)? debugWorkThumbnailOf;

final class WorkSentAttachments {
  WorkSentAttachments._();

  static final WorkSentAttachments instance = WorkSentAttachments._();

  /// The most thumbnails kept; the oldest leave first.
  static const int capacity = 60;

  /// The most bytes all thumbnails take on disk.
  static const int maxBytes = 12 * 1024 * 1024;

  /// Images larger than this get no thumbnail (the normaliser's limit).
  static const int maxSourceBytes = ProfileImageNormalizer.maxInputBytes;

  static const String folderName = 'work_sent_thumbnails';

  final Map<String, ({String path, int bytes})> _paths = {};

  /// The one sweep of an earlier run's files; a thumbnail is written only
  /// after it ended, so it never deletes one of this run.
  Future<void>? _sweep;

  /// The thumbnails' folder, once known: only files inside it are deleted.
  String? _folderPath;

  /// Remembers the local file of attachment [id] (a thumbnail of ours, or a
  /// file the caller owns: only our own files are ever deleted).
  void remember(String id, String localPath, {int bytes = 0}) {
    if (id.isEmpty || localPath.isEmpty) return;
    final old = _paths.remove(id);
    if (old != null && old.path != localPath) unawaited(_delete(old.path));
    _paths[id] = (path: localPath, bytes: bytes);
    var total = _paths.values.fold<int>(0, (sum, e) => sum + e.bytes);
    while (_paths.length > capacity ||
        (total > maxBytes && _paths.length > 1)) {
      final oldest = _paths.keys.first;
      final gone = _paths.remove(oldest)!;
      total -= gone.bytes;
      unawaited(_delete(gone.path));
    }
  }

  /// Makes and remembers a small thumbnail of the image at [localPath] for
  /// attachment [id]. Reads the file now (the caller deletes it after this
  /// completes); never throws: an image that cannot be read or decoded is
  /// shown by its kind and name.
  Future<void> rememberThumbnail(String id, String localPath) async {
    if (id.isEmpty || localPath.isEmpty) return;
    try {
      final source = File(localPath);
      final length = await source.length();
      if (length <= 0 || length > maxSourceBytes) return;
      final bytes = await source.readAsBytes();
      final thumbnail = await _thumbnailOf(bytes);
      if (thumbnail == null || thumbnail.isEmpty) return;
      final folder = await _folder();
      final name = sha256.convert(id.codeUnits).toString().substring(0, 32);
      final file = File('${folder.path}/$name.png');
      await file.writeAsBytes(thumbnail, flush: true);
      remember(id, file.path, bytes: thumbnail.length);
    } on Object catch (error) {
      debugPrint('[work] thumbnail not kept (${error.runtimeType})');
    }
  }

  /// Deletes the thumbnails an earlier run left, once (the app's start calls
  /// it, so they do not wait for the next image sent). Never throws.
  Future<void> sweep() async {
    try {
      await _folder();
    } on Object catch (error) {
      debugPrint('[work] thumbnails not swept (${error.runtimeType})');
    }
  }

  /// The local file the app keeps for [id], if it still knows it.
  String? localPathOf(String id) => _paths[id]?.path;

  void forget(String id) {
    final gone = _paths.remove(id);
    if (gone != null) unawaited(_delete(gone.path));
  }

  /// Forgets everything (tests), deleting our own files.
  @visibleForTesting
  Future<void> clear() async {
    final all = _paths.values.map((e) => e.path).toList();
    _paths.clear();
    for (final path in all) {
      await _delete(path);
    }
    _sweep = null;
    _folderPath = null;
  }

  static Future<Uint8List?> _thumbnailOf(Uint8List image) async {
    final override = debugWorkThumbnailOf;
    if (override != null) return override(image);
    try {
      return (await ProfileImageNormalizer.normalize(image)).bytes;
    } on FormatException {
      return null;
    }
  }

  Future<Directory> _folder() async {
    final override = debugWorkThumbnailFolder;
    final folder = override != null
        ? await override()
        : Directory(
            '${(await getApplicationSupportDirectory()).path}/$folderName',
          );
    if (!await folder.exists()) await folder.create(recursive: true);
    _folderPath = folder.path;
    await (_sweep ??= _sweepOld(folder));
    return folder;
  }

  /// An earlier run's thumbnails: nothing indexes them any more. Never
  /// fails: what cannot be listed or deleted is left for the next run.
  Future<void> _sweepOld(Directory folder) async {
    final known = {for (final e in _paths.values) e.path};
    try {
      await for (final entity in folder.list()) {
        if (entity is File && !known.contains(entity.path)) {
          try {
            await entity.delete();
          } on FileSystemException {
            // Left for the next run.
          }
        }
      }
    } on FileSystemException {
      // Left for the next run.
    }
  }

  /// Deletes [path] only when it is one of our thumbnails.
  Future<void> _delete(String path) async {
    final folder = _folderPath;
    if (folder == null ||
        !path.startsWith('$folder${Platform.pathSeparator}')) {
      return;
    }
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Gone already.
    }
  }
}
