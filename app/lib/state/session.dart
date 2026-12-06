import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart' as rust;
import '../src/rust/api/members.dart' as members;
import '../widgets/mxc_image.dart';
import 'appearance.dart';
import 'call.dart';
import 'chat_list_changes.dart';
import 'files.dart';
import 'incoming_calls.dart';
import 'notifications.dart';
import 'drafts.dart';
import 'pack_usage.dart';
import 'push.dart';
import 'connection.dart';
import 'security.dart';
import 'settings.dart';

enum SessionStatus { restoring, loggedOut, loggedIn }

/// Owns the logged-in Rust client and tells the UI which screen to show.
class SessionController extends ChangeNotifier {
  /// One account, living in `dataDir` (`Accounts` picks the folder).
  ///
  /// Pack usage (recent packs first in the picker), device settings and the
  /// media cache are saved in the account folder only with `savePackUsage`;
  /// otherwise they stay in memory (tests).
  SessionController({
    required this._dataDir,
    this._savePackUsage = false,
    Appearance? appearance,
  }) : appearance = appearance ?? Appearance();

  /// Accent colour and light/dark mode; there whether logged in or not.
  final Appearance appearance;

  final bool _savePackUsage;

  /// Which packs were used when; `null` while logged out.
  PackUsage? packUsage;

  /// Unsent text per chat; `null` while logged out.
  Drafts? drafts;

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

  /// Own name and picture, for the account switcher; `null` until loaded.
  final profile = ValueNotifier<members.UserProfile?>(null);

  /// Chats with something new (low priority ones only for mentions); counted
  /// only after [watchNews], i.e. when there is more than one account.
  final news = ValueNotifier<int>(0);
  StreamSubscription<List<rust.ChatListEntry>>? _newsWatch;

  /// Asked after a password login, before the account is used; throwing
  /// signs the new session out again (`Accounts` refuses a second login of
  /// the same account).
  Future<void> Function(rust.TesseraClient)? checkLogin;

  /// Set right after a password login, so the app can offer to confirm the new
  /// session once. Restored sessions don't get the prompt again.
  bool freshLogin = false;

  final Future<String> Function() _dataDir;

  /// The account's folder.
  Future<String> dataDir() => _dataDir();

  /// Run before logging out, while the client still works (e.g. to stop pushes).
  final beforeLogout = <Future<void> Function(rust.TesseraClient)>[];

  /// A notification of this account was clicked (set by `Accounts`, which
  /// puts the account on screen).
  VoidCallback? onOpenRequest;

  /// Called after [logout], once the account is gone (set by `Accounts`).
  Future<void> Function()? onLoggedOut;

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
    try {
      await checkLogin?.call(c);
    } catch (_) {
      await c.logout().catchError((Object e) => debugPrint('logout: $e'));
      rethrow;
    }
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
    await _newsWatch?.cancel();
    _newsWatch = null;
    news.value = 0;
    profile.value = null;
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
    drafts?.close();
    drafts = null;
    settings?.close();
    settings = null;
    security?.dispose();
    security = null;
    connection?.dispose();
    connection = null;
    freshLogin = false;
    status = SessionStatus.loggedOut;
    notifyListeners();
    try {
      await c?.logout();
    } finally {
      await onLoggedOut?.call();
    }
  }

  Future<void> _activate(rust.TesseraClient c) async {
    client = c;
    packUsage = PackUsage(
      file: _savePackUsage ? File('${await _dataDir()}/pack_usage.json') : null,
    );
    drafts = Drafts(
      file: _savePackUsage ? File('${await _dataDir()}/drafts.json') : null,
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
    final notifications = this.notifications = NotificationController(
      c,
      settings: settings,
    );
    notifications.openRequests.addListener(() {
      if (notifications.openRequests.value != null) onOpenRequest?.call();
    });
    incomingCalls = IncomingCalls(c, notifications: notifications);
    security = SecurityController(c);
    connection = ConnectionController(c.watchOnline());
    status = SessionStatus.loggedIn;
    notifyListeners();
    unawaited(refreshProfile());
    await c.startSync();
  }

  /// Loads own name and picture again (after changing them).
  Future<void> refreshProfile() async {
    final c = client;
    if (c == null) return;
    try {
      final me = await c.userProfile(userId: c.userId());
      if (client == c) profile.value = me;
    } catch (e) {
      debugPrint('profile: $e');
    }
  }

  /// Starts counting [news]; each watch costs a room list in Rust, so only
  /// while there are other accounts to compare with.
  void watchNews() {
    final c = client;
    if (c == null || _newsWatch != null) return;
    _newsWatch = c.watchRooms().listen(
      (rooms) => news.value = rooms
          .where((r) => r.isLowPriority ? r.unreadMentions > 0 : r.hasNews)
          .length,
      onError: (Object e) => debugPrint('news: $e'),
    );
  }
}
