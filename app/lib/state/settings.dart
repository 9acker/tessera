import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Settings for this device only (not synced to the account), kept in a small
/// file in the account folder, so signing out removes them with it.
class DeviceSettings extends ChangeNotifier {
  DeviceSettings({this.file}) {
    try {
      final f = file;
      if (f != null && f.existsSync()) {
        final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        _notifications = json['notifications'] as bool? ?? true;
      }
    } catch (e) {
      debugPrint('settings: $e');
    }
  }

  /// `null` keeps them in memory only (tests).
  final File? file;
  bool _closed = false;

  bool _notifications = true;

  /// Show notifications for new messages here (and, on Android, get pushes).
  bool get notifications => _notifications;
  set notifications(bool on) {
    if (on == _notifications) return;
    _notifications = on;
    _save();
    notifyListeners();
  }

  /// Stops saving (on sign-out, so the deleted account folder isn't recreated).
  void close() => _closed = true;

  /// Written right away: the app exits without exit handlers (see linux main.cc).
  void _save() {
    final f = file;
    if (f == null || _closed) return;
    try {
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({'notifications': _notifications}));
    } catch (e) {
      debugPrint('settings: could not save: $e');
    }
  }
}
