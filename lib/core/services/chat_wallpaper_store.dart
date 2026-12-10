import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How much of the chat photo shows through: the theme's chat surface is
/// laid over it with [veil] opacity (Faint 0.88, Medium 0.75, Strong 0.55,
/// decided 2026-12-02), so the photo shows 12 / 25 / 45 %.
enum ChatWallpaperStrength {
  faint(0.88),
  medium(0.75),
  strong(0.55);

  const ChatWallpaperStrength(this.veil);

  /// Opacity of the theme-coloured veil over the photo.
  final double veil;
}

/// The one chat background photo of this device.
///
/// The picked photo is copied into the app's private storage (one file, the
/// last write wins) and never leaves the device. There is no default photo:
/// until the owner picks one the chat looks exactly as it did.
class ChatWallpaperStore extends ChangeNotifier {
  ChatWallpaperStore._(this._prefs, this._directory) {
    final stored = _prefs?.getString(strengthKey);
    _strength = ChatWallpaperStrength.values.firstWhere(
      (s) => s.name == stored,
      orElse: () => ChatWallpaperStrength.faint,
    );
  }

  static const String strengthKey = 'chat_wallpaper_strength';
  static const String fileName = 'chat_wallpaper.bin';

  final SharedPreferences? _prefs;
  final Future<Directory> Function()? _directory;
  late ChatWallpaperStrength _strength;
  Uint8List? _bytes;
  MemoryImage? _image;
  int _generation = 0;
  Future<void> _disk = Future<void>.value();

  static ChatWallpaperStore? _shared;

  /// Without [load] (tests, previews) the store is empty and never touches
  /// the disk: no photo, the chat as it always was.
  static ChatWallpaperStore get shared =>
      _shared ??= ChatWallpaperStore._(null, null);

  /// Reads the strength and the stored photo, if any. [directory] defaults
  /// to the app's private support directory.
  static Future<ChatWallpaperStore> load([
    SharedPreferences? prefs,
    Future<Directory> Function()? directory,
  ]) async {
    final resolved = prefs ?? await SharedPreferences.getInstance();
    final store = ChatWallpaperStore._(
      resolved,
      directory ?? getApplicationSupportDirectory,
    );
    await store._readStored();
    final previous = _shared;
    _shared = store;
    previous?.notifyListeners();
    return store;
  }

  @visibleForTesting
  static void debugUse(ChatWallpaperStore? store) => _shared = store;

  /// A store that keeps everything in memory (tests).
  @visibleForTesting
  factory ChatWallpaperStore.memory({
    Uint8List? bytes,
    ChatWallpaperStrength strength = ChatWallpaperStrength.faint,
  }) {
    final store = ChatWallpaperStore._(null, null).._strength = strength;
    if (bytes != null) store._publish(bytes);
    return store;
  }

  ChatWallpaperStrength get strength => _strength;

  bool get hasPhoto => _bytes != null;

  /// The photo, built once per write: its identity is the image cache key,
  /// so typing or scrolling never decodes it again.
  MemoryImage? get image => _image;

  Future<File?> _file() async {
    final dir = _directory;
    if (dir == null) return null;
    return File('${(await dir()).path}${Platform.pathSeparator}$fileName');
  }

  Future<void> _readStored() async {
    try {
      final file = await _file();
      if (file == null || !await file.exists()) return;
      final bytes = await file.readAsBytes();
      if (bytes.isNotEmpty) _publish(bytes);
    } catch (_) {
      // An unreadable copy is the same as none: the chat as it was.
    }
  }

  void _publish(Uint8List? bytes) {
    _bytes = bytes;
    _image = bytes == null ? null : MemoryImage(bytes);
  }

  /// Disk writes run one after another, in call order: what is on disk is
  /// always the last call's (a late «Quitar» never lets an older photo back).
  Future<void> _serial(Future<void> Function() op) {
    final run = _disk.then((_) => op());
    _disk = run.catchError((Object _) {});
    return run;
  }

  /// Keeps [bytes] as the chat photo, replacing the previous one.
  Future<void> setPhoto(Uint8List bytes) async {
    final generation = ++_generation;
    await _serial(() async {
      final file = await _file();
      if (file == null) return;
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    });
    // The last write wins: an older pick that finished later is dropped.
    if (generation != _generation) return;
    _publish(bytes);
    notifyListeners();
  }

  /// Forgets the photo: the chat goes back to its plain surface.
  Future<void> clear() async {
    ++_generation;
    final hadPhoto = _bytes != null;
    _publish(null);
    if (hadPhoto) notifyListeners();
    try {
      await _serial(() async {
        final file = await _file();
        if (file != null && await file.exists()) await file.delete();
      });
    } catch (_) {}
  }

  Future<void> setStrength(ChatWallpaperStrength value) async {
    if (_strength == value) return;
    _strength = value;
    notifyListeners();
    await _prefs?.setString(strengthKey, value.name);
  }
}

/// Opens the system photo picker (Android Photo Picker: no storage
/// permission) for the one chat photo. Null when nothing was picked.
Future<Uint8List?> pickChatWallpaperPhoto() async {
  final implementation = ImagePickerPlatform.instance;
  if (implementation is ImagePickerAndroid) {
    implementation.useAndroidPhotoPicker = true;
  }
  final file = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    // A phone screen's worth: the copy kept on the device stays small.
    maxWidth: 2560,
    maxHeight: 2560,
    imageQuality: 90,
    requestFullMetadata: false,
  );
  return file?.readAsBytes();
}
