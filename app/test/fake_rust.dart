import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/api/security.dart';
import 'package:tessera/src/rust/api/timeline.dart';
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

  /// Media requests so far; handles in [brokenMedia] fail.
  final mediaRequests = <({String handle, int? maxSize, bool animated})>[];
  final brokenMedia = <String>{};

  @override
  Future<Uint8List> media({
    required String handle,
    int? maxSize,
    required bool animated,
  }) async {
    mediaRequests.add((handle: handle, maxSize: maxSize, animated: animated));
    if (brokenMedia.contains(handle)) {
      throw rustError('could not load media', '404');
    }
    return tinyPng;
  }

  // Security: tests push statuses and requests, and script recovery results.
  final security = StreamController<SecurityInfo>.broadcast();
  final verificationRequests =
      StreamController<SessionVerification>.broadcast();
  bool otherSessions = true;
  final recoverAttempts = <String>[];
  String? validRecoveryKey = 'EsTj 3yST y93F';
  int recoveryEnabled = 0;
  FakeVerification? lastOutgoing;

  @override
  Stream<SecurityInfo> watchSecurity() => security.stream;

  @override
  Stream<SessionVerification> watchVerificationRequests() =>
      verificationRequests.stream;

  @override
  Future<bool> hasOtherSessions() async => otherSessions;

  @override
  Future<void> recover({required String key}) async {
    recoverAttempts.add(key);
    if (key.trim() != validRecoveryKey) {
      throw rustError(
        'That recovery key or passphrase doesn\'t match',
        'mac mismatch',
      );
    }
  }

  @override
  Future<String> enableRecovery() async {
    recoveryEnabled++;
    return 'EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd';
  }

  @override
  Future<SessionVerification> verifyWithOtherSession() async =>
      lastOutgoing = FakeVerification();

  /// Timelines opened so far, by room ID.
  final timelines = <String, FakeTimeline>{};

  @override
  Future<ChatTimeline> openTimeline({required String roomId}) async =>
      timelines.putIfAbsent(roomId, FakeTimeline.new);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records actions; tests push diffs into [changes] as Rust would.
class FakeTimeline implements ChatTimeline {
  final changes = StreamController<List<TimelineChange>>.broadcast();
  final sent = <({String body, String? replyTo})>[];
  final edits = <({String key, String body})>[];
  final reactions = <({String key, String reaction})>[];
  final deleted = <String>[];
  int markReads = 0;
  int olderLoads = 0;
  bool startReached = false;

  @override
  Stream<List<TimelineChange>> watch() => changes.stream;

  void reset(List<TimelineRow> rows) =>
      changes.add([TimelineChange(op: ChangeOp.reset, index: 0, items: rows)]);

  void push(TimelineRow row) => changes.add([
    TimelineChange(op: ChangeOp.pushBack, index: 0, items: [row]),
  ]);

  void replace(int index, TimelineRow row) => changes.add([
    TimelineChange(op: ChangeOp.replace, index: index, items: [row]),
  ]);

  @override
  Future<void> sendText({required String body, String? replyTo}) async =>
      sent.add((body: body, replyTo: replyTo));

  @override
  Future<void> editText({required String key, required String body}) async =>
      edits.add((key: key, body: body));

  @override
  Future<void> toggleReaction({
    required String key,
    required String reaction,
  }) async => reactions.add((key: key, reaction: reaction));

  @override
  Future<void> delete({required String key}) async => deleted.add(key);

  @override
  Future<void> markRead() async => markReads++;

  @override
  Future<bool> loadOlder({required int count}) async {
    olderLoads++;
    return startReached;
  }

  @override
  Future<void> loadReplyDetails({required String key}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Today at [hour]:[minute], so day dividers and clock times are predictable.
int today(int hour, [int minute = 0]) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day, hour, minute).millisecondsSinceEpoch;
}

TimelineRow dayRow(int ts) =>
    TimelineRow(id: 'day-$ts', kind: RowKind.dayDivider, timestamp: ts);

TimelineRow msg(
  String key,
  String text, {
  String sender = '@bob:example.org',
  String? name,
  bool own = false,
  int? ts,
  MessageKind kind = MessageKind.text,
  ReplyQuote? reply,
  List<ReactionCount> reactions = const [],
  DeliveryState delivery = DeliveryState.sent,
  bool edited = false,
  String? media,
  String? thumbnail,
  String? avatar,
}) {
  final senderId = own ? '@alice:example.org' : sender;
  return TimelineRow(
    id: 'row-$key',
    kind: RowKind.message,
    timestamp: ts ?? today(12),
    message: ChatMessage(
      key: key,
      senderId: senderId,
      senderName: name ?? (own ? 'Alice' : 'Bob'),
      isOwn: own,
      senderAvatar: avatar,
      kind: kind,
      media: media,
      thumbnail: thumbnail,
      text: text,
      reply: reply,
      reactions: reactions,
      delivery: delivery,
      edited: edited,
      canReply: true,
      canEdit: own,
    ),
  );
}

ChatListEntry room(
  String name, {
  String? id,
  int unread = 0,
  int mentions = 0,
  bool direct = false,
  bool invite = false,
  int? lastActivity,
  String? lastMessage,
  String? lastSender,
  String? avatar,
}) => ChatListEntry(
  id: id ?? '!$name:example.org',
  name: name,
  isDirect: direct,
  isInvite: invite,
  unreadMessages: unread,
  unreadMentions: mentions,
  lastActivity: lastActivity,
  lastMessage: lastMessage,
  lastMessageSender: lastSender,
  avatarUrl: avatar,
);

FakeRust? _installed;

/// Returns the fake Rust core in a clean state. `RustLib` can only be initialised
/// once per process, so the same instance is reused and reset.
FakeRust installFakeRust() {
  if (_installed == null) RustLib.initMock(api: _installed = FakeRust());
  return _installed!..reset();
}

/// A valid 1×1 PNG.
final tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

SecurityInfo securityInfo({
  required bool verified,
  required RecoveryState recovery,
}) => SecurityInfo(
  verified: verified,
  recovery: recovery,
  needsConfirmation: !verified || recovery == RecoveryState.needsKey,
);

/// A verification the test steps through by pushing [updates].
class FakeVerification implements SessionVerification {
  final updates = StreamController<VerificationUpdate>.broadcast();
  final calls = <String>[];

  void step(
    VerificationStage stage, {
    List<VerificationEmoji> emojis = const [],
    String? reason,
  }) => updates.add(
    VerificationUpdate(stage: stage, emojis: emojis, reason: reason),
  );

  @override
  Stream<VerificationUpdate> watch() => updates.stream;

  @override
  Future<void> accept() async => calls.add('accept');

  @override
  Future<void> confirm() async => calls.add('confirm');

  @override
  Future<void> mismatch() async => calls.add('mismatch');

  @override
  Future<void> cancel() async => calls.add('cancel');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const sevenEmoji = [
  VerificationEmoji(symbol: '🐶', name: 'Dog'),
  VerificationEmoji(symbol: '🔑', name: 'Key'),
  VerificationEmoji(symbol: '🚀', name: 'Rocket'),
  VerificationEmoji(symbol: '🎸', name: 'Guitar'),
  VerificationEmoji(symbol: '🌵', name: 'Cactus'),
  VerificationEmoji(symbol: '🍕', name: 'Pizza'),
  VerificationEmoji(symbol: '⏰', name: 'Clock'),
];
