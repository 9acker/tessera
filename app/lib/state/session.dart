import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../src/rust/api/client.dart' as rust;
import '../widgets/mxc_image.dart';
import 'security.dart';

enum SessionStatus { restoring, loggedOut, loggedIn }

/// Owns the logged-in Rust client and tells the UI which screen to show.
class SessionController extends ChangeNotifier {
  /// [dataDir] overrides where the account lives (tests).
  SessionController({Future<String> Function()? dataDir})
    : _dataDir = dataDir ?? _defaultDataDir;

  SessionStatus status = SessionStatus.restoring;
  rust.TesseraClient? client;

  /// Media of the logged-in account, shared by every screen.
  MediaCache? media;

  /// Trust state of this session; `null` while logged out.
  SecurityController? security;

  /// Set right after a password login, so the app can offer to confirm the new
  /// session once. Restored sessions don't get the prompt again.
  bool freshLogin = false;

  final Future<String> Function() _dataDir;

  static Future<String> _defaultDataDir() async =>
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
    client = null;
    media = null;
    security?.dispose();
    security = null;
    freshLogin = false;
    status = SessionStatus.loggedOut;
    notifyListeners();
    await c?.logout();
  }

  Future<void> _activate(rust.TesseraClient c) async {
    client = c;
    media = MediaCache(
      (handle, maxSize, animated) =>
          c.media(handle: handle, maxSize: maxSize, animated: animated),
    );
    security = SecurityController(c);
    status = SessionStatus.loggedIn;
    notifyListeners();
    await c.startSync();
  }
}
