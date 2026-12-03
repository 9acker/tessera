import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'appearance.dart';
import 'session.dart';

/// The accounts on this device. All of them sync and notify; one is on screen.
///
/// Each account has its own folder below a base folder; `accounts.json` there
/// keeps their order and which one is active. The first account's folder is
/// `account` (where the app kept its only account before), new ones go to
/// `accounts/<id>`.
class Accounts extends ChangeNotifier {
  Accounts._(this._base, this.appearance) : _create = null;

  /// One account, saved nowhere (tests). `create` makes the session of an
  /// added account in the given folder.
  Accounts.single(SessionController session, {this._create})
    : _base = null,
      appearance = session.appearance {
    _add(session, 'account');
    _active = session;
  }

  /// Loads the list from [base] (default: the app's support folder, or
  /// `TESSERA_ACCOUNT_DIR` for a test account next to the real one).
  static Future<Accounts> open({
    required Appearance appearance,
    String? base,
  }) async {
    base ??=
        Platform.environment['TESSERA_ACCOUNT_DIR'] ??
        (await getApplicationSupportDirectory()).path;
    final accounts = Accounts._(base, appearance);
    await accounts._load();
    return accounts;
  }

  static const _file = 'accounts.json';
  static const _firstDir = 'account';

  /// Where the account folders live; `null` keeps everything in memory.
  final String? _base;

  /// Shared by all accounts.
  final Appearance appearance;

  final SessionController Function(String dir)? _create;

  final _sessions = <SessionController>[];
  final _dirs = <SessionController, String>{};
  late SessionController _active;

  /// The accounts, in the user's order.
  List<SessionController> get all => List.unmodifiable(_sessions);

  /// The account on screen.
  SessionController get active => _active;

  /// A stable name for [session] (its folder), e.g. for push registrations.
  String keyOf(SessionController session) => _dirs[session]!;

  /// The account named [key] by [keyOf].
  SessionController? byKey(String key) {
    for (final MapEntry(key: s, value: dir) in _dirs.entries) {
      if (dir == key) return s;
    }
    return null;
  }

  /// An account being signed in; the login screen shows while it is set.
  SessionController? get adding => _adding;
  SessionController? _adding;
  String? _addingDir;

  Future<void> _load() async {
    final base = _base!;
    var dirs = <String>[];
    String? active;
    final file = File('$base/$_file');
    try {
      final json = jsonDecode(await file.readAsString()) as Map;
      dirs = [for (final d in json['accounts'] as List) d as String];
      active = json['active'] as String?;
    } on PathNotFoundException {
      await _migrateTestAccount(base);
    } catch (e) {
      debugPrint('accounts: $e');
    }
    if (dirs.isEmpty) dirs = [_firstDir];
    for (final dir in dirs) {
      _add(_session(dir), dir);
    }
    _active = _sessions.firstWhere(
      (s) => _dirs[s] == active,
      orElse: () => _sessions.first,
    );
  }

  /// A test account (`TESSERA_ACCOUNT_DIR`) used to live right in the base
  /// folder; it moves into `account/` like on a real install.
  static Future<void> _migrateTestAccount(String base) async {
    final dir = Directory(base);
    if (!File('$base/session.json').existsSync()) return;
    final target = Directory('$base/$_firstDir');
    await target.create(recursive: true);
    await for (final entry in dir.list()) {
      final name = entry.path.substring(base.length + 1);
      if (name == _firstDir) continue;
      await entry.rename('${target.path}/$name');
    }
  }

  SessionController _session(String dir) => _create?.call(dir) ?? _stored(dir);

  SessionController _stored(String dir) => SessionController(
    dataDir: () async => '$_base/$dir',
    savePackUsage: true,
    appearance: appearance,
  );

  void _add(SessionController session, String dir) {
    _sessions.add(session);
    _dirs[session] = dir;
    session.addListener(_changed);
    session.onLoggedOut = () => _loggedOut(session);
    session.onOpenRequest = () => activate(session);
  }

  void _changed() {
    // With several accounts, the switcher shows what is new on the others.
    if (_sessions.length > 1) {
      for (final s in _sessions) {
        s.watchNews();
      }
    }
    notifyListeners();
  }

  /// Shows the login screen for another account; [cancelAdd] goes back.
  void add() {
    if (_adding != null) return;
    final dir =
        'accounts/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final session = _session(dir)..status = SessionStatus.loggedOut;
    session.checkLogin = (client) async {
      final id = client.userId();
      if (_sessions.any((s) => s.client?.userId() == id)) {
        throw AlreadySignedIn(id);
      }
    };
    session.addListener(_addingChanged);
    _adding = session;
    _addingDir = dir;
    notifyListeners();
  }

  void _addingChanged() {
    final session = _adding;
    if (session == null || session.status != SessionStatus.loggedIn) return;
    session.removeListener(_addingChanged);
    session.checkLogin = null;
    _adding = null;
    _add(session, _addingDir!);
    _active = session;
    _changed();
    _save();
  }

  /// Leaves the login screen of [add] without a new account.
  Future<void> cancelAdd() async {
    final session = _adding;
    if (session == null) return;
    session.removeListener(_addingChanged);
    _adding = null;
    notifyListeners();
    // A failed login may have left a store behind.
    final base = _base;
    if (base != null) {
      final dir = Directory('$base/$_addingDir');
      if (dir.existsSync()) await dir.delete(recursive: true);
    }
  }

  /// Puts [session] on screen.
  Future<void> activate(SessionController session) async {
    assert(_sessions.contains(session));
    if (session == _active) return;
    _active = session;
    notifyListeners();
    await _save();
  }

  /// Restores every account; the active one decides what the app shows.
  Future<void> restore() async {
    await Future.wait([for (final s in _sessions) s.restore()]);
  }

  /// Starts syncing again (the app came back to the front).
  void startSync() {
    for (final s in _sessions) {
      s.client?.startSync();
    }
  }

  /// Stops all syncs, e.g. before the app exits.
  Future<void> stopSync() async {
    await Future.wait([
      for (final s in _sessions)
        if (s.client case final c?) c.stopSync(),
    ]);
  }

  /// An account was signed out: it goes away unless it was the last one, which
  /// stays to show the login screen.
  Future<void> _loggedOut(SessionController session) async {
    if (_sessions.length == 1) return;
    session.removeListener(_changed);
    session.onLoggedOut = null;
    session.onOpenRequest = null;
    _sessions.remove(session);
    _dirs.remove(session);
    if (_active == session) _active = _sessions.first;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final base = _base;
    if (base == null) return;
    try {
      final file = File('$base/$_file');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'accounts': [for (final s in _sessions) _dirs[s]],
          'active': _dirs[_active],
        }),
      );
    } catch (e) {
      debugPrint('accounts: could not save: $e');
    }
  }

  @override
  void dispose() {
    for (final s in _sessions) {
      s.removeListener(_changed);
    }
    super.dispose();
  }
}

/// The account signed in again is already there.
class AlreadySignedIn implements Exception {
  const AlreadySignedIn(this.userId);
  final String userId;

  @override
  String toString() => 'You are already signed in as $userId.';
}
