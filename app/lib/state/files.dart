import 'dart:io';

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../src/rust/api/timeline.dart' as rust;
import '../widgets/photo_editor.dart';
import 'media_player.dart' show looksLikeVideo;

/// What the app needs from the platform for files. Tests replace these.
class FilePlatform {
  /// Lets the user choose files to send; their paths, or none if cancelled.
  static Future<List<String>> Function() pick = _pick;

  /// Lets the user choose one picture (an avatar); its path, or null.
  static Future<String?> Function() pickImage = _pickImage;

  /// Where received files are saved.
  static Future<String> Function() downloadsDir = _downloadsDir;

  /// Opens a file with the app the system uses for it.
  static Future<void> Function(String path) open = _open;

  /// Writes the photo at `path` cropped and turned as `edit` says into a new
  /// file; its path.
  static Future<String> Function(String path, PhotoEdit edit) editImage =
      _editImage;

  static Future<String> _editImage(String path, PhotoEdit edit) async {
    final dir = await getTemporaryDirectory();
    final c = edit.crop;
    return rust.editImage(
      path: path,
      // A folder per edit: the file keeps its name for the recipient.
      dir:
          '${dir.path}/tessera-edited/${DateTime.now().microsecondsSinceEpoch}',
      quarterTurns: edit.quarterTurns % 4,
      left: c.left,
      top: c.top,
      width: c.width,
      height: c.height,
    );
  }

  static Future<List<String>> _pick() async {
    final files = await fs.openFiles();
    return [for (final f in files) f.path];
  }

  static Future<String?> _pickImage() async {
    final file = await fs.openFile(
      acceptedTypeGroups: const [
        fs.XTypeGroup(
          label: 'Pictures',
          extensions: ['jpg', 'jpeg', 'png', 'gif', 'webp'],
          mimeTypes: ['image/jpeg', 'image/png', 'image/gif', 'image/webp'],
          uniformTypeIdentifiers: ['public.image'],
        ),
      ],
    );
    return file?.path;
  }

  static Future<String> _downloadsDir() async {
    final dir =
        await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
    return dir.path;
  }

  static Future<void> _open(String path) async {
    if (!await launchUrl(Uri.file(path))) {
      throw 'no app to open ${path.split(Platform.pathSeparator).last}';
    }
  }
}

/// Makes videos smaller before they're sent (standard quality). Only Android
/// has an encoder at hand (Media3 Transformer); elsewhere [compress] is null and
/// videos go as they are.
class VideoCompression {
  /// The compressed copy of `path` (or `path` itself if it's small already);
  /// `onProgress` gets 0..1.
  static Future<String> Function(
    String path,
    void Function(double progress) onProgress,
  )?
  compress = Platform.isAndroid ? _android : null;

  static const _channel = MethodChannel('tessera/video');
  static final _listeners = <String, void Function(double)>{};

  static Future<String> _android(
    String path,
    void Function(double) onProgress,
  ) async {
    if (_listeners.isEmpty) {
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'progress') return;
        final args = call.arguments as Map;
        _listeners[args['path']]?.call((args['percent'] as int) / 100);
      });
    }
    _listeners[path] = onProgress;
    try {
      final out = await _channel.invokeMethod<String>('compress', {
        'path': path,
      });
      return out ?? path;
    } finally {
      _listeners.remove(path);
    }
  }
}

/// Saves received files to the downloads folder, once per file and session, and
/// opens them. Listen to show progress.
class Downloads extends ChangeNotifier {
  Downloads(this._save, {this.cacheDir});

  /// Where media is kept for playing (in the account folder, so signing out
  /// removes it); without, the system temp folder.
  final Future<String> Function()? cacheDir;

  /// (media handle, folder, file name) → saved path.
  final Future<String> Function(String handle, String dir, String filename)
  _save;

  final _saved = <String, String>{};
  final _running = <String, Future<String>>{};

  final _fetching = <String>{};

  /// Whether `handle` is here already (saved, or in the media cache from
  /// playing it), so opening it costs no download.
  Future<bool> isLocal(String handle) async {
    final saved = _saved[handle];
    if (saved != null && File(saved).existsSync()) return true;
    if (_fetching.contains(handle) || _running.containsKey(handle)) {
      return false;
    }
    final base = cacheDir == null
        ? '${Directory.systemTemp.path}/tessera-media'
        : await cacheDir!();
    final dir = Directory('$base/${_folderFor(handle)}');
    return dir.existsSync() &&
        dir.listSync().whereType<File>().any(
          (f) => !f.uri.pathSegments.last.startsWith('.tessera-'),
        );
  }

  /// Being downloaded (to save, or to play).
  bool isSaving(String handle) =>
      _running.containsKey(handle) || _fetching.contains(handle);

  /// Downloads `handle` as `filename`; a second call returns the same file, unless
  /// it was deleted since.
  Future<String> save(String handle, String filename) {
    final known = _saved[handle];
    if (known != null && File(known).existsSync()) return Future.value(known);
    return _running[handle] ??= () async {
      notifyListeners();
      try {
        final path = await _save(
          handle,
          await FilePlatform.downloadsDir(),
          filename,
        );
        _saved[handle] = path;
        return path;
      } finally {
        _running.remove(handle);
        notifyListeners();
      }
    }();
  }

  final _playable = <String, Future<String>>{};

  /// A local copy of `handle` to play (videos, audio): downloaded once into the
  /// media cache, one folder per handle, so names can't clash.
  Future<String> playable(String handle, String filename) {
    final known = _playable[handle];
    if (known != null) return known;
    final f = () async {
      final base = cacheDir == null
          ? '${Directory.systemTemp.path}/tessera-media'
          : await cacheDir!();
      final dir = Directory('$base/${_folderFor(handle)}');
      if (dir.existsSync()) {
        final files = dir
            .listSync()
            .whereType<File>()
            .where((f) => !f.uri.pathSegments.last.startsWith('.tessera-'))
            .toList();
        if (files.isNotEmpty) return files.first.path;
      }
      dir.createSync(recursive: true);
      _fetching.add(handle);
      notifyListeners();
      try {
        return await _save(handle, dir.path, filename);
      } finally {
        _fetching.remove(handle);
        notifyListeners();
      }
    }();
    _playable[handle] = f;
    // A failed download may be retried.
    f.catchError((Object _) {
      _playable.remove(handle);
      return '';
    });
    return f;
  }

  /// A stable folder name per handle (`String.hashCode` isn't stable).
  static String _folderFor(String handle) {
    var h = 0xcbf29ce484222325;
    for (final c in handle.codeUnits) {
      h = ((h ^ c) * 0x100000001b3) & 0xffffffffffff;
    }
    return h.toRadixString(16);
  }

  /// Saves (if needed) and opens the file.
  Future<void> open(String handle, String filename) async =>
      FilePlatform.open(await save(handle, filename));
}

class DownloadsScope extends InheritedWidget {
  const DownloadsScope({
    super.key,
    required this.downloads,
    required super.child,
  });

  final Downloads downloads;

  static Downloads? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DownloadsScope>()?.downloads;

  @override
  bool updateShouldNotify(DownloadsScope old) => old.downloads != downloads;
}

/// `1.4 MB`, `820 KB`, `12 bytes`.
String formatBytes(int bytes) {
  if (bytes < 1000) return bytes == 1 ? '1 byte' : '$bytes bytes';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1000;
  var i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  final digits = v < 10 ? 1 : 0;
  return '${v.toStringAsFixed(digits)} ${units[i]}';
}

/// A short type label for a file: its extension (`PDF`), else from the MIME type.
String fileTypeLabel(String filename, String? mimetype) {
  final dot = filename.lastIndexOf('.');
  if (dot > 0 && dot < filename.length - 1 && filename.length - dot <= 6) {
    return filename.substring(dot + 1).toUpperCase();
  }
  final sub = mimetype?.split('/').last;
  return sub == null || sub == 'octet-stream' ? 'File' : sub.toUpperCase();
}

/// Lowercase extensions that are sent as photos.
const photoExtensions = {'jpg', 'jpeg', 'png', 'gif', 'webp'};

/// "photo", "3 videos", "2 files": what is about to be sent.
String describeAttachments(List<String> paths) {
  final n = paths.length;
  final noun = paths.every(looksLikePhoto)
      ? 'photo'
      : paths.every(looksLikeVideo)
      ? 'video'
      : 'file';
  return n == 1 ? noun : '$n ${noun}s';
}

/// Photos the editor can crop (not GIFs: they'd lose their animation).
bool canEditPhoto(String path) =>
    looksLikePhoto(path) && !path.toLowerCase().endsWith('.gif');

bool looksLikePhoto(String path) =>
    photoExtensions.contains(path.split('.').last.toLowerCase());
