import 'dart:io';

import 'package:file_selector/file_selector.dart' as fs;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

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

/// Saves received files to the downloads folder, once per file and session, and
/// opens them. Listen to show progress.
class Downloads extends ChangeNotifier {
  Downloads(this._save);

  /// (media handle, folder, file name) → saved path.
  final Future<String> Function(String handle, String dir, String filename)
  _save;

  final _saved = <String, String>{};
  final _running = <String, Future<String>>{};

  bool isSaving(String handle) => _running.containsKey(handle);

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

bool looksLikePhoto(String path) =>
    photoExtensions.contains(path.split('.').last.toLowerCase());
