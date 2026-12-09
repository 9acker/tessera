import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:tessera/src/rust/api/calls.dart';
import 'package:tessera/src/rust/api/account.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/api/directory.dart';
import 'package:tessera/src/rust/api/emoji.dart';
import 'package:tessera/src/rust/api/members.dart';
import 'package:tessera/src/rust/api/notifications.dart';
import 'package:tessera/src/rust/api/security.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/src/rust/frb_generated.dart';
import 'package:tessera/state/notifications.dart';

/// Stands in for the Rust core so widget tests run without the native library.
class FakeRust implements RustLibApi {
  /// What `login` does; defaults to succeeding with [client].
  Future<TesseraClient> Function(String server, String user, String password)?
  onLogin;
  Future<TesseraClient?> Function()? onRestore;

  /// Per account folder; wins over [onRestore].
  Future<TesseraClient?> Function(String dataDir)? onRestoreIn;

  var client = FakeClient();
  final logins = <({String server, String user, String password})>[];

  void reset() {
    onLogin = null;
    onRestore = null;
    onRestoreIn = null;
    client = FakeClient();
    logins.clear();
    NotificationPlatform.instance = notificationsShown = FakeNotifications();
  }

  @override
  Future<String> crateApiNotificationsDiscoverPushGateway({
    required String endpoint,
  }) async => '${Uri.parse(endpoint).origin}/_matrix/push/v1/notify';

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
      onRestoreIn?.call(dataDir) ?? onRestore?.call() ?? Future.value(null);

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
  Stream<List<SpaceEntry>> crateApiClientTesseraClientWatchSpaces({
    required TesseraClient that,
  }) => that.watchSpaces();

  @override
  Stream<bool> crateApiClientTesseraClientWatchOnline({
    required TesseraClient that,
  }) => that.watchOnline();

  @override
  List<UnicodeEmoji> crateApiEmojiStandardEmojis() => fakeStandardEmoji;

  @override
  List<EmojiMatch> crateApiEmojiSuggestStandardEmojis({
    required String query,
    required int limit,
  }) => [
    for (final e in fakeStandardEmoji)
      for (final code in e.shortcodes)
        if (code.startsWith(query)) EmojiMatch(emoji: e.emoji, shortcode: code),
  ].take(limit).toList();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const fakeStandardEmoji = [
  UnicodeEmoji(
    emoji: '😄',
    name: 'grinning face with smiling eyes',
    shortcodes: ['smile'],
    category: EmojiCategory.smileys,
  ),
  UnicodeEmoji(
    emoji: '😊',
    name: 'smiling face with smiling eyes',
    shortcodes: ['blush'],
    category: EmojiCategory.smileys,
  ),
  UnicodeEmoji(
    emoji: '👍',
    name: 'thumbs up',
    shortcodes: ['+1', 'thumbsup'],
    category: EmojiCategory.people,
  ),
  UnicodeEmoji(
    emoji: '🐱',
    name: 'cat face',
    shortcodes: ['cat'],
    category: EmojiCategory.animals,
  ),
];

/// How a Rust `anyhow::Error` reaches Dart.
AnyhowException rustError(String context, String cause) =>
    AnyhowException('$context\n\nCaused by:\n    $cause');

class FakeClient implements TesseraClient {
  FakeClient({this.id = '@alice:example.org', this.name = 'Alice'});

  /// Own user ID and display name.
  final String id;
  final String name;

  final rooms = StreamController<List<ChatListEntry>>.broadcast();
  int watchCalls = 0;
  int syncStarts = 0;
  int logouts = 0;

  @override
  String userId() => id;

  /// Whether the server is reachable, as the sync reports it.
  final online = StreamController<bool>.broadcast();

  @override
  Stream<bool> watchOnline() => online.stream;

  @override
  Stream<List<ChatListEntry>> watchRooms() {
    watchCalls++;
    return rooms.stream;
  }

  /// The joined spaces, as the space service reports them.
  final spaces = StreamController<List<SpaceEntry>>.broadcast();

  @override
  Stream<List<SpaceEntry>> watchSpaces() => spaces.stream;

  @override
  Future<void> startSync() async => syncStarts++;

  /// Chat-list actions so far, e.g. `('read', '!a:x')`, `('favourite', '!a:x', true)`.
  final roomActions = <(String, String, bool?)>[];

  /// Makes the next chat-list action fail.
  bool failRoomActions = false;

  Future<void> _roomAction(String what, String roomId, [bool? value]) async {
    if (failRoomActions) {
      throw rustError('Could not change the chat', 'offline');
    }
    roomActions.add((what, roomId, value));
  }

  @override
  Future<void> markRoomRead({required String roomId}) =>
      _roomAction('read', roomId);

  @override
  Future<void> markRoomUnread({required String roomId}) =>
      _roomAction('unread', roomId);

  @override
  Future<void> setRoomFavourite({
    required String roomId,
    required bool favourite,
  }) => _roomAction('favourite', roomId, favourite);

  @override
  Future<void> setRoomLowPriority({
    required String roomId,
    required bool lowPriority,
  }) => _roomAction('lowPriority', roomId, lowPriority);

  @override
  Future<void> stopSync() async {}

  @override
  Future<void> logout() async => logouts++;

  /// Media requests so far; handles in [brokenMedia] fail.
  final mediaRequests = <({String handle, int? maxSize, bool animated})>[];
  final brokenMedia = <String>{};

  /// Like servers that make JPEG thumbnails (no transparency).
  bool jpegThumbnails = false;

  /// Also for "animated" thumbnails, as servers do for images that don't move.
  bool jpegAnimatedThumbnails = false;

  final notifications = StreamController<NewNotification>.broadcast();

  /// Chats read now (their notification is taken back).
  final reads = StreamController<String>.broadcast();

  /// Pushers registered: (endpoint, gateway); removed ones: endpoints.
  final pushers = <(String, String)>[];
  final removedPushers = <String>[];

  /// What a push payload (as UTF-8) turns into.
  NewNotification? Function(String payload) onPush = (_) => null;

  @override
  Future<void> registerPusher({
    required String endpoint,
    required String gateway,
    required String appId,
    required String deviceName,
    required String lang,
  }) async => pushers.add((endpoint, gateway));

  @override
  Future<void> unregisterPusher({
    required String endpoint,
    required String appId,
  }) async => removedPushers.add(endpoint);

  @override
  Future<NewNotification?> notificationForPush({
    required List<int> payload,
  }) async => onPush(utf8.decode(payload));

  @override
  Stream<NewNotification> watchNotifications() => notifications.stream;

  @override
  Stream<String> watchReads() => reads.stream;

  /// Media saved to disk: (handle, dir, filename).
  final saved = <(String, String, String)>[];

  @override
  Future<String> saveMedia({
    required String handle,
    required String dir,
    required String filename,
  }) async {
    saved.add((handle, dir, filename));
    final path = '$dir/$filename';
    if (Directory(dir).existsSync()) File(path).writeAsStringSync(handle);
    return path;
  }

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
    if (jpegThumbnails && maxSize != null && !animated) return fakeJpeg;
    if (jpegAnimatedThumbnails && maxSize != null && animated) return fakeJpeg;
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

  final everywhereCalls =
      <({String roomId, String stateKey, bool legacy, bool enabled})>[];
  bool failEverywhere = false;

  @override
  Future<void> setPackEverywhere({
    required String roomId,
    required String stateKey,
    required bool legacy,
    required bool enabled,
  }) async {
    everywhereCalls.add((
      roomId: roomId,
      stateKey: stateKey,
      legacy: legacy,
      enabled: enabled,
    ));
    if (failEverywhere) throw rustError('could not save', 'M_FORBIDDEN');
  }

  // New chats, groups, joining and invitations.
  List<Person> people = const [];
  final searches = <String>[];
  final directChats = <String>[];
  final groups =
      <({String name, String? topic, List<String> people, bool encrypted})>[];
  final joins = <String>[];
  final accepted = <String>[];
  final declined = <String>[];
  String? joinError;

  @override
  Future<List<Person>> searchPeople({required String query}) async {
    searches.add(query);
    final q = query.toLowerCase();
    return people
        .where((p) => '${p.displayName} ${p.userId}'.toLowerCase().contains(q))
        .toList();
  }

  @override
  Future<String> openDirectChat({required String userId}) async {
    directChats.add(userId);
    return '!dm-$userId';
  }

  @override
  Future<String> createGroup({
    required String name,
    String? topic,
    required List<String> people,
    required bool encrypted,
  }) async {
    groups.add((
      name: name,
      topic: topic,
      people: people,
      encrypted: encrypted,
    ));
    return '!group:example.org';
  }

  /// What each space holds, joined or not, by space ID.
  final childrenOfSpace = <String, List<SpaceChildEntry>>{};

  /// Rooms joined from a space: (room ID, via).
  final spaceJoins = <(String, List<String>)>[];

  @override
  Future<List<SpaceChildEntry>> spaceChildren({
    required String spaceId,
  }) async => childrenOfSpace[spaceId] ?? const [];

  @override
  Future<String> joinSpaceChild({
    required String roomId,
    required List<String> via,
  }) async {
    spaceJoins.add((roomId, via));
    if (joinError != null) throw rustError(joinError!, 'M_FORBIDDEN');
    return roomId;
  }

  @override
  Future<String> joinRoom({required String address}) async {
    joins.add(address);
    if (joinError != null) throw rustError(joinError!, 'M_NOT_FOUND');
    return '!joined:example.org';
  }

  @override
  Future<InviteInfo> inviteInfo({required String roomId}) async =>
      const InviteInfo(
        inviterId: '@bob:example.org',
        inviterName: 'Bob',
        isDirect: false,
      );

  @override
  Future<void> acceptInvite({required String roomId}) async =>
      accepted.add(roomId);

  @override
  Future<void> declineInvite({required String roomId}) async =>
      declined.add(roomId);

  // The own account and its sessions.
  final displayNames = <String>[];
  final avatars = <String>[];
  List<AccountSession> accountSessions = const [];
  final signOutAttempts = <(String, String?)>[];
  final renamedSessions = <(String, String)>[];

  @override
  Future<void> setDisplayName({required String name}) async =>
      displayNames.add(name);

  @override
  Future<void> setAvatar({required String path}) async => avatars.add(path);

  @override
  Future<List<AccountSession>> sessions() async => accountSessions;

  @override
  Future<void> renameSession({
    required String deviceId,
    required String name,
  }) async => renamedSessions.add((deviceId, name));

  /// Like Synapse: the password "pw" is needed.
  @override
  Future<SignOutResult> signOutSession({
    required String deviceId,
    String? password,
  }) async {
    signOutAttempts.add((deviceId, password));
    if (password == null) return SignOutResult.passwordNeeded;
    if (password != 'pw') return SignOutResult.wrongPassword;
    accountSessions = [
      for (final s in accountSessions)
        if (s.deviceId != deviceId) s,
    ];
    return SignOutResult.done;
  }

  // Chat details, members and profiles.
  List<Member> members = const [];
  final verifiedUsers = <String>{};
  final changedIdentities = <String>{};
  final withdrawn = <String>[];

  /// The last verification started with someone ([verifyUser]).
  FakeVerification? lastUserVerification;

  @override
  Future<SessionVerification> verifyUser({required String userId}) async =>
      lastUserVerification = FakeVerification(otherUser: userId);

  @override
  Future<void> withdrawVerification({required String userId}) async {
    withdrawn.add(userId);
    changedIdentities.remove(userId);
  }

  final removed = <String>[];
  final left = <String>[];
  final notificationModes = <NotificationMode>[];

  @override
  Future<RoomDetails> roomDetails({required String roomId}) async =>
      RoomDetails(
        id: roomId,
        name: 'Family',
        topic: 'Dinner plans',
        isDirect: false,
        isEncrypted: true,
        canEdit: true,
        canSetAvatar: true,
        canInvite: true,
        notifications: notificationModes.lastOrNull ?? NotificationMode.all,
      );

  @override
  Future<List<Member>> roomMembers({required String roomId}) async => members;

  @override
  Future<UserProfile> userProfile({
    required String userId,
    String? roomId,
  }) async {
    final m = members.where((m) => m.userId == userId).firstOrNull;
    return UserProfile(
      userId: userId,
      displayName: userId == this.userId()
          ? displayNames.lastOrNull ?? name
          : m?.displayName,
      isMe: userId == this.userId(),
      ignored: false,
      verified: verifiedUsers.contains(userId),
      identityChanged: changedIdentities.contains(userId),
      canVerify: userId != this.userId(),
      role: removed.contains(userId) ? null : m?.role,
      canRemove: m != null && !removed.contains(userId),
      canBan: false,
    );
  }

  @override
  Future<void> removeMember({
    required String roomId,
    required String userId,
    String? reason,
  }) async => removed.add(userId);

  @override
  Future<void> leaveRoom({required String roomId}) async => left.add(roomId);

  @override
  Future<void> setNotificationMode({
    required String roomId,
    required NotificationMode mode,
  }) async => notificationModes.add(mode);

  /// Packs that newly opened timelines offer.
  List<ImagePack> packs = [];

  /// Timelines opened so far, by room ID.
  final timelines = <String, FakeTimeline>{};

  /// The next [openTimeline] calls fail (e.g. opening took too long).
  int failOpens = 0;

  @override
  Future<ChatTimeline> openTimeline({required String roomId}) async {
    if (failOpens > 0) {
      failOpens--;
      throw Exception('opening the chat took too long');
    }
    return timelines.putIfAbsent(
      roomId,
      () => FakeTimeline()..packList = packs,
    );
  }

  /// Incoming rings; tests add them as sync would.
  final rings = StreamController<CallRing>.broadcast();

  @override
  Stream<CallRing> watchRings() => rings.stream;

  /// Who is in each room's call; tests add updates.
  final callMembers = StreamController<List<String>>.broadcast();

  @override
  Stream<List<String>> watchCall({required String roomId}) =>
      callMembers.stream;

  /// Declined rings (event IDs).
  final declinedRings = <String>[];

  @override
  Future<void> declineCall({
    required String roomId,
    required String eventId,
  }) async => declinedRings.add(eventId);

  /// Calls joined so far, newest last.
  final calls = <FakeActiveCall>[];

  /// Set to make joining a call fail.
  Object? callError;

  /// Whether our server can start calls (has a LiveKit service).
  bool callService = true;

  @override
  Future<bool> callsAvailable() async => callService;

  /// Calls joined from now on are end-to-end encrypted.
  bool encryptedCalls = false;

  /// Calls joined from now on are in a direct chat and ring with this ID.
  String? directRing;

  @override
  Future<ActiveCall> joinCall({
    required String roomId,
    required bool video,
  }) async {
    if (callError case final e?) throw e;
    final call = FakeActiveCall(roomId, video)
      ..keys = encryptedCalls ? StreamController<CallMediaKey>() : null
      ..direct = directRing != null
      ..ring = directRing;
    calls.add(call);
    return call;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A joined call; records leaving.
class FakeActiveCall implements ActiveCall {
  FakeActiveCall(this.room, this.video);
  final String room;
  final bool video;
  int leaves = 0;

  /// A direct chat; [ring] is the ring we sent starting it.
  bool direct = false;
  String? ring;
  int heartbeats = 0;
  @override
  void heartbeat() => heartbeats++;

  @override
  bool isDirect() => direct;
  @override
  String? ringEventId() => ring;

  @override
  String roomId() => room;
  @override
  String livekitUrl() => 'wss://sfu.example.org';
  @override
  String livekitToken() => 'jwt';
  @override
  Future<void> leave() async => leaves++;

  /// Set to make the call end-to-end encrypted; tests add keys.
  StreamController<CallMediaKey>? keys;
  @override
  bool encrypted() => keys != null;
  @override
  Stream<CallMediaKey> watchMediaKeys() => keys!.stream;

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

  /// How many of the next [loadOlder] calls fail (no network).
  int olderFailures = 0;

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

  bool failSends = false;

  @override
  Future<void> sendText({required String body, String? replyTo}) async {
    if (failSends) throw rustError('could not send', 'offline');
    sent.add((body: body, replyTo: replyTo));
  }

  @override
  Future<void> editText({required String key, required String body}) async =>
      edits.add((key: key, body: body));

  @override
  Future<void> toggleReaction({
    required String key,
    required String reaction,
    String? shortcode,
  }) async {
    reactions.add((key: key, reaction: reaction));
    reactionShortcodes.add(shortcode);
  }

  final reactionShortcodes = <String?>[];

  @override
  Future<void> delete({required String key}) async => deleted.add(key);

  @override
  Future<void> markRead() async => markReads++;

  /// Called by [loadOlder]: tests add the older messages here.
  void Function()? onLoadOlder;

  @override
  Future<bool> loadOlder({required int count}) async {
    olderLoads++;
    if (olderFailures > 0) {
      olderFailures--;
      throw Exception('operation timed out');
    }
    onLoadOlder?.call();
    return startReached;
  }

  @override
  Future<void> loadReplyDetails({required String key}) async =>
      replyDetailsLoaded.add(key);

  final replyDetailsLoaded = <String>[];

  /// What [search] finds; the queries asked are kept in [searches].
  List<SearchHit> Function(String query) onSearch = (_) => const [];
  final searches = <String>[];

  @override
  Future<List<SearchHit>> search({required String query}) async {
    searches.add(query);
    return onSearch(query);
  }

  final forwarded = <({List<String> keys, String roomId})>[];

  @override
  Future<int> forward({
    required List<String> keys,
    required String roomId,
  }) async {
    forwarded.add((keys: keys, roomId: roomId));
    return keys.length;
  }

  final typingNames = StreamController<List<String>>.broadcast();
  final typingSent = <bool>[];

  @override
  Stream<List<String>> watchTyping() => typingNames.stream;

  @override
  Future<void> setTyping({required bool typing}) async =>
      typingSent.add(typing);

  List<ImagePack> packList = [];
  final stickersSent = <PackItem>[];
  final filesSent = <({String path, String? caption, String? replyTo})>[];

  @override
  Future<void> sendFile({
    required String path,
    String? caption,
    String? replyTo,
    MediaPreview? preview,
    required bool originalQuality,
  }) async {
    filesSent.add((path: path, caption: caption, replyTo: replyTo));
    previews.add(preview);
    originals.add(originalQuality);
  }

  /// Per sent file, whether it went in original quality.
  final originals = <bool>[];

  /// Per sent file, what the player found out (videos and audio).
  final previews = <MediaPreview?>[];

  @override
  Future<List<ImagePack>> packs() async => packList;

  int packRefreshes = 0;

  @override
  Future<List<ImagePack>> refreshPacks() async {
    packRefreshes++;
    return packList;
  }

  /// Packs pushed by the core when they changed while the chat is open.
  final packChanges = StreamController<List<ImagePack>>.broadcast();
  bool closed = false;

  @override
  Stream<List<ImagePack>> watchPacks() => packChanges.stream;

  @override
  void close() => closed = true;

  @override
  Future<void> sendSticker({required PackItem sticker}) async =>
      stickersSent.add(sticker);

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
  List<RichBlock>? rich,
  bool jumbo = false,
  List<Reader> readBy = const [],
  String? caption,
  String? mimetype,
  int? size,
  int? width,
  int? height,
  int? duration,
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
      rich:
          rich ??
          [
            paragraph([span(text)]),
          ],
      jumbo: jumbo,
      readBy: readBy,
      caption: caption,
      mimetype: mimetype,
      size: size == null ? null : BigInt.from(size),
      media: media,
      thumbnail: thumbnail,
      width: width,
      height: height,
      durationMs: duration,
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
  bool space = false,
  int? lastActivity,
  String? lastMessage,
  String? lastSender,
  String? avatar,
  bool markedUnread = false,
  bool favourite = false,
  bool lowPriority = false,
  int inCall = 0,
}) => ChatListEntry(
  id: id ?? '!$name:example.org',
  name: name,
  isDirect: direct,
  isInvite: invite,
  isSpace: space,
  unreadMessages: unread,
  unreadMentions: mentions,
  markedUnread: markedUnread,
  isFavourite: favourite,
  isLowPriority: lowPriority,
  lastActivity: lastActivity,
  lastMessage: lastMessage,
  lastMessageSender: lastSender,
  avatarUrl: avatar,
  callParticipants: inCall,
);

SpaceEntry space(
  String name, {
  String? id,
  int level = 0,
  List<String> rooms = const [],
  String? avatar,
}) => SpaceEntry(
  id: id ?? '!$name:example.org',
  name: name,
  avatarUrl: avatar,
  level: level,
  roomIds: rooms,
);

SpaceChildEntry spaceChild(
  String name, {
  String? id,
  String? topic,
  int members = 3,
  bool isSpace = false,
  bool suggested = false,
  bool joined = false,
  bool canJoin = true,
}) => SpaceChildEntry(
  id: id ?? '!$name:example.org',
  name: name,
  topic: topic,
  members: members,
  isSpace: isSpace,
  suggested: suggested,
  joined: joined,
  canJoin: canJoin,
  via: const ['example.org'],
);

FakeRust? _installed;

/// Returns the fake Rust core in a clean state. `RustLib` can only be initialised
/// once per process, so the same instance is reused and reset.
FakeRust installFakeRust() {
  if (_installed == null) RustLib.initMock(api: _installed = FakeRust());
  return _installed!..reset();
}

late FakeNotifications notificationsShown;

class FakeNotifications implements NotificationPlatform {
  void Function(String? account, String roomId)? onOpen;
  void Function(CallNotice call)? onCall;

  /// Call notification ID → the call, what's showing now.
  final calls = <int, CallNotice>{};

  /// Notification ID → (title, body, roomId, sound), what's showing now.
  final showing =
      <int, ({String title, String body, String roomId, bool sound})>{};

  /// The account of each notification in [showing].
  final accounts = <int, String>{};

  @override
  Future<void> init(
    void Function(String? account, String roomId) onOpen, {
    void Function(CallNotice call)? onCall,
  }) async {
    this.onOpen = onOpen;
    this.onCall = onCall;
    // Like the plugin: ready only once initialised (asynchronously); what's
    // shown before is dropped.
    await Future<void>.value();
    ready = true;
  }

  /// [init] has finished.
  bool ready = false;

  @override
  Future<void> showCall({required int id, required CallNotice call}) async {
    if (ready) calls[id] = call;
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String roomId,
    required String account,
    required bool sound,
  }) async {
    if (ready) {
      showing[id] = (title: title, body: body, roomId: roomId, sound: sound);
      accounts[id] = account;
    }
  }

  @override
  Future<void> cancel(int id) async {
    showing.remove(id);
    calls.remove(id);
  }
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
  needsConfirmation: !verified,
  needsRecoveryKey: verified && recovery == RecoveryState.needsKey,
);

/// A verification the test steps through by pushing [updates].
class FakeVerification implements SessionVerification {
  FakeVerification({this.otherUser});

  /// Set when verifying another person; null for the user's own sessions.
  final String? otherUser;

  @override
  String? otherUserId() => otherUser;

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

RichBlock paragraph(
  List<RichSpan> spans, {
  RichBlockKind kind = RichBlockKind.paragraph,
  int level = 0,
  int? number,
  int quoteDepth = 0,
}) => RichBlock(
  kind: kind,
  level: level,
  number: number,
  quoteDepth: quoteDepth,
  spans: spans,
);

RichSpan span(
  String text, {
  bool bold = false,
  bool italic = false,
  bool code = false,
  bool spoiler = false,
  String? link,
  String? mention,
  String? emoteUrl,
  String? emoteShortcode,
}) => RichSpan(
  text: text,
  bold: bold,
  italic: italic,
  underline: false,
  strike: false,
  code: code,
  spoiler: spoiler,
  link: link,
  mention: mention,
  emoteUrl: emoteUrl,
  emoteShortcode: emoteShortcode,
);

PackItem packItem(
  String shortcode, {
  bool emoticon = true,
  bool sticker = false,
}) => PackItem(
  shortcode: shortcode,
  url: 'mxc://example.org/$shortcode',
  description: shortcode,
  emoticon: emoticon,
  sticker: sticker,
);

/// Starts like a JPEG; only its first bytes are ever looked at.
final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10]);
