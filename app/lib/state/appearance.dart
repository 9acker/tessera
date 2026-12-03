import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../theme.dart';

/// Accent colour and light/dark mode. Kept outside the account folder, so the
/// login screen has it too and signing out keeps it.
class Appearance extends ChangeNotifier {
  /// `file: null` keeps the choice in memory only (tests).
  Appearance({this.file}) {
    try {
      final f = file;
      if (f != null && f.existsSync()) {
        final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        if (json['accent'] case final int argb) _accent = Color(argb);
        _mode = ThemeMode.values.asNameMap()[json['mode']] ?? ThemeMode.system;
      }
    } catch (e) {
      debugPrint('appearance: $e');
    }
  }

  /// Next to the account folder: `<support>/appearance.json`, or for a test
  /// account (`TESSERA_ACCOUNT_DIR`) `<that dir>.appearance.json`.
  static Future<Appearance> open() async {
    final account = Platform.environment['TESSERA_ACCOUNT_DIR'];
    final path = account != null
        ? '$account.appearance.json'
        : '${(await getApplicationSupportDirectory()).path}/appearance.json';
    return Appearance(file: File(path));
  }

  final File? file;

  Color _accent = defaultAccent;
  ThemeMode _mode = ThemeMode.system;

  Color get accent => _accent;
  set accent(Color c) {
    if (c.toARGB32() == _accent.toARGB32()) return;
    _accent = c;
    _changed();
  }

  ThemeMode get mode => _mode;
  set mode(ThemeMode m) {
    if (m == _mode) return;
    _mode = m;
    _changed();
  }

  void _changed() {
    _save();
    notifyListeners();
  }

  /// Written right away: the app exits without exit handlers (see linux main.cc).
  void _save() {
    final f = file;
    if (f == null) return;
    try {
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(
        jsonEncode({'accent': _accent.toARGB32(), 'mode': _mode.name}),
      );
    } catch (e) {
      debugPrint('appearance: could not save: $e');
    }
  }
}
