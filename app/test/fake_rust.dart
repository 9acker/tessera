import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/frb_generated.dart';

/// Stands in for the Rust core so widget tests run without the native library.
class FakeRust implements RustLibApi {
  /// What `login` does; defaults to succeeding with [client].
  Future<TesseraClient> Function(String server, String user, String password)?
  onLogin;
  Future<TesseraClient?> Function()? onRestore;

  var client = FakeClient();
  final logins = <({String server, String user, String password})>[];

  void reset() {
    onLogin = null;
    onRestore = null;
    client = FakeClient();
    logins.clear();
  }

  @override
  Future<TesseraClient> crateApiClientLogin({
    required String dataDir,
    required String server,
    required String user,
    required String password,
  }) {
    logins.add((server: server, user: user, password: password));
    return onLogin?.call(server, user, password) ?? Future.value(client);
  }

  @override
  Future<TesseraClient?> crateApiClientRestore({required String dataDir}) =>
      onRestore?.call() ?? Future.value(null);

  @override
  Future<void> crateApiClientTesseraClientLogout({
    required TesseraClient that,
  }) => (that as FakeClient).logout();

  @override
  Future<void> crateApiClientTesseraClientStartSync({
    required TesseraClient that,
  }) => (that as FakeClient).startSync();

  @override
  Future<void> crateApiClientTesseraClientStopSync({
    required TesseraClient that,
  }) => (that as FakeClient).stopSync();

  @override
  String crateApiClientTesseraClientUserId({required TesseraClient that}) =>
      that.userId();

  @override
  Stream<List<ChatListEntry>> crateApiClientTesseraClientWatchRooms({
    required TesseraClient that,
  }) => that.watchRooms();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// How a Rust `anyhow::Error` reaches Dart.
AnyhowException rustError(String context, String cause) =>
    AnyhowException('$context\n\nCaused by:\n    $cause');

class FakeClient implements TesseraClient {
  final rooms = StreamController<List<ChatListEntry>>.broadcast();
  int watchCalls = 0;
  int syncStarts = 0;
  int logouts = 0;

  @override
  String userId() => '@alice:example.org';

  @override
  Stream<List<ChatListEntry>> watchRooms() {
    watchCalls++;
    return rooms.stream;
  }

  @override
  Future<void> startSync() async => syncStarts++;

  @override
  Future<void> stopSync() async {}

  @override
  Future<void> logout() async => logouts++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ChatListEntry room(
  String name, {
  String? id,
  int unread = 0,
  int mentions = 0,
  bool direct = false,
  bool invite = false,
  int? lastActivity,
}) => ChatListEntry(
  id: id ?? '!$name:example.org',
  name: name,
  isDirect: direct,
  isInvite: invite,
  unreadMessages: unread,
  unreadMentions: mentions,
  lastActivity: lastActivity,
);

FakeRust? _installed;

/// Returns the fake Rust core in a clean state. `RustLib` can only be initialised
/// once per process, so the same instance is reused and reset.
FakeRust installFakeRust() {
  if (_installed == null) RustLib.initMock(api: _installed = FakeRust());
  return _installed!..reset();
}
