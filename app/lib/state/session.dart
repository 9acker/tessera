import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../src/rust/api/client.dart' as rust;
import '../widgets/mxc_image.dart';
import 'appearance.dart';
import 'call.dart';
import 'files.dart';
import 'incoming_calls.dart';
import 'notifications.dart';
import 'pack_usage.dart';
import 'push.dart';
import 'connection.dart';
import 'security.dart';
import 'settings.dart';

enum SessionStatus { restoring, loggedOut, loggedIn }

/// Owns the logged-in Rust client and tells the UI which screen to show.
class SessionController extends ChangeNotifier {
  /// [dataDir] overrides where the account lives (tests).
  ///
  /// Pack usage (recent packs first in the picker) is saved in the account folder;
  /// with a custom [dataDir] it stays in memory unless [savePackUsage] is set.
  SessionController({
    Future<String> Function()? dataDir,
    bool? savePackUsage,
    Appearance? appearance,
  }) : _dataDir = dataDir ?? _defaultDataDir,
       _savePackUsage = savePackUsage ?? dataDir == null,
       appearance = appearance ?? Appearance();

  /// Accent colour and light/dark mode; there whether logged in or not.
  final Appearance appearance;

  final bool _savePackUsage;

  /// Which packs were used when; `null` while logged out.
  PackUsage? packUsage;

  SessionStatus status = SessionStatus.restoring;
  rust.TesseraClient? client;

  /// Media of the logged-in account, shared by every screen.
  MediaCache? media;

  /// Received files saved to disk; `null` while logged out.
  Downloads? downloads;

  /// System notifications for new messages; `null` while logged out.
  NotificationController? notifications;

  /// Incoming calls ringing; `null` while logged out.
  IncomingCalls? incomingCalls;

  /// Trust state of this session; `null` while logged out.
  SecurityController? security;
  ConnectionController? connection;

  /// This device's settings; `null` while logged out.
  DeviceSettings? settings;

  /// Pushes (Android only); set when the push service starts.
  PushService? push;

  /// Set right after a password login, so the app can offer to confirm the new
  /// session once. Restored sessions don't get the prompt again.
  bool freshLogin = false;

  final Future<String> Function() _dataDir;

  /// The account's folder.
  Future<String> dataDir() => _dataDir();

  /// Run before logging out, while the client still works (e.g. to stop pushes).
  final beforeLogout = <Future<void> Function(rust.TesseraClient)>[];

  /// `TESSERA_ACCOUNT_DIR` puts the account elsewhere: test accounts next to
  /// the real one (`scripts/run-desktop --account`).
  static Future<String> _defaultDataDir() async =>
      Platform.environment['TESSERA_ACCOUNT_DIR'] ??
      '${(await getApplicationSupportDirectory()).path}/account';

  Future<void> restore() async {
    try {
      final restored = await rust.restore(dataDir: await _dataDir());
      if (restored != null) {
        await _activate(restored);
        return;
      }
    } catch (e) {
      debugPrint('restore failed: $e');
    }
    status = SessionStatus.loggedOut;
    notifyListeners();
  }

  /// Throws with a user-presentable message on failure.
  Future<void> login({
    required String server,
    required String user,
    required String password,
  }) async {
    final c = await rust.login(
      dataDir: await _dataDir(),
      server: server,
      user: user,
      password: password,
    );
    freshLogin = true;
    await _activate(c);
  }

  Future<void> logout() async {
    final c = client;
    if (c != null) {
      for (final hook in beforeLogout) {
        await hook(c);
      }
    }
    client = null;
    media = null;
    downloads = null;
    // Calls first: they listen to the notifications.
    incomingCalls?.dispose();
    incomingCalls = null;
    notifications?.dispose();
    notifications = null;
    await CallController.current.value?.hangUp();
    packUsage?.close();
    packUsage = null;
    settings?.close();
    settings = null;
    security?.dispose();
    security = null;
    connection?.dispose();
    connection = null;
    freshLogin = false;
    status = SessionStatus.loggedOut;
    notifyListeners();
    await c?.logout();
  }

  Future<void> _activate(rust.TesseraClient c) async {
    client = c;
    packUsage = PackUsage(
      file: _savePackUsage ? File('${await _dataDir()}/pack_usage.json') : null,
    );
    settings = DeviceSettings(
      file: _savePackUsage ? File('${await _dataDir()}/settings.json') : null,
    );
    media = MediaCache(
      (handle, maxSize, animated) =>
          c.media(handle: handle, maxSize: maxSize, animated: animated),
    );
    final mediaDir = '${await _dataDir()}/media';
    downloads = Downloads(
      (handle, dir, filename) =>
          c.saveMedia(handle: handle, dir: dir, filename: filename),
      cacheDir: _savePackUsage ? () async => mediaDir : null,
    );
    notifications = NotificationController(c, settings: settings);
    incomingCalls = IncomingCalls(c, notifications: notifications);
    security = SecurityController(c);
    connection = ConnectionController(c.watchOnline());
    status = SessionStatus.loggedIn;
    notifyListeners();
    await c.startSync();
  }
}
