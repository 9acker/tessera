import '../src/rust/api/client.dart';

/// Changes made from the chat list (read, pinned, low priority) that the server
/// hasn't confirmed yet. They show at once; the next sync brings them for real.
class ChatListChanges {
  ChatListChanges({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final _byRoom = <String, _Change>{};

  /// How long a change shows without the server confirming it. Long enough for a
  /// slow sync; short enough that a stale guess doesn't stick (a message that
  /// arrives right after "mark as read" keeps the count above zero).
  static const maxAge = Duration(seconds: 15);

  bool get isEmpty => _byRoom.isEmpty;

  void markRead(String roomId) => _change(roomId)
    ..read = true
    ..unread = null;

  void markUnread(String roomId) => _change(roomId)
    ..unread = true
    ..read = null;

  /// Pinning takes a chat out of low priority, like the server does.
  void setFavourite(String roomId, bool favourite) {
    final c = _change(roomId)..favourite = favourite;
    if (favourite) c.lowPriority = false;
  }

  /// Low priority unpins a chat, like the server does.
  void setLowPriority(String roomId, bool lowPriority) {
    final c = _change(roomId)..lowPriority = lowPriority;
    if (lowPriority) c.favourite = false;
  }

  /// Drops the guesses for [roomId] (the request failed).
  void forget(String roomId) => _byRoom.remove(roomId);

  /// [rooms] with the pending changes applied. Changes the server has caught up
  /// with, or that are too old, are dropped.
  List<ChatListEntry> apply(List<ChatListEntry> rooms) {
    if (_byRoom.isEmpty) return rooms;
    final now = _now();
    _byRoom.removeWhere((_, c) => now.difference(c.at) > maxAge);
    final out = <ChatListEntry>[];
    for (final r in rooms) {
      final c = _byRoom[r.id];
      if (c == null) {
        out.add(r);
      } else if (c.confirmedBy(r)) {
        _byRoom.remove(r.id);
        out.add(r);
      } else {
        out.add(c.applyTo(r));
      }
    }
    return out;
  }

  _Change _change(String roomId) =>
      (_byRoom[roomId] ??= _Change(_now()))..at = _now();
}

class _Change {
  _Change(this.at);

  DateTime at;
  bool? read, unread, favourite, lowPriority;

  bool confirmedBy(ChatListEntry r) =>
      (read != true ||
          (r.unreadMessages == 0 &&
              r.unreadMentions == 0 &&
              !r.markedUnread)) &&
      (unread != true || r.markedUnread) &&
      (favourite == null || r.isFavourite == favourite) &&
      (lowPriority == null || r.isLowPriority == lowPriority);

  ChatListEntry applyTo(ChatListEntry r) => ChatListEntry(
    id: r.id,
    name: r.name,
    avatarUrl: r.avatarUrl,
    isDirect: r.isDirect,
    isInvite: r.isInvite,
    isSpace: r.isSpace,
    unreadMessages: read == true ? 0 : r.unreadMessages,
    unreadMentions: read == true ? 0 : r.unreadMentions,
    markedUnread: read == true ? false : (unread ?? r.markedUnread),
    isFavourite: favourite ?? r.isFavourite,
    isLowPriority: lowPriority ?? r.isLowPriority,
    lastActivity: r.lastActivity,
    lastMessage: r.lastMessage,
    lastMessageSender: r.lastMessageSender,
    callParticipants: r.callParticipants,
  );
}

/// How the chat list groups chats.
extension ChatListGroups on List<ChatListEntry> {
  /// Pinned chats first (in recency order), then the rest; without low priority.
  List<ChatListEntry> get mainList => [
    ...where((r) => r.isFavourite && !r.isLowPriority),
    ...where((r) => !r.isFavourite && !r.isLowPriority),
  ];

  List<ChatListEntry> get lowPriority => where((r) => r.isLowPriority).toList();

  /// Everything, in the order search should rank equal matches.
  List<ChatListEntry> get allGrouped => [...mainList, ...lowPriority];
}

extension ChatListEntryUnread on ChatListEntry {
  /// Something new, or marked unread by the user.
  bool get hasNews => unreadMessages > 0 || unreadMentions > 0 || markedUnread;
}
