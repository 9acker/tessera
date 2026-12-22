import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/members.dart';
import '../perf.dart';
import '../src/rust/api/timeline.dart';
import 'files.dart';
import 'media_player.dart';

/// What the composer is doing besides writing a new message.
sealed class ComposerMode {
  const ComposerMode();
}

class Composing extends ComposerMode {
  const Composing();
}

class Replying extends ComposerMode {
  const Replying(this.message);
  final ChatMessage message;
}

class Editing extends ComposerMode {
  const Editing(this.message);
  final ChatMessage message;
}

/// One open chat: its rows (oldest first), paging, and the composer state.
class TimelineController extends ChangeNotifier {
  TimelineController({required this.client, required this.roomId}) {
    _open();
  }

  final _opened = Stopwatch()..start();

  final TesseraClient client;
  final String roomId;

  ChatTimeline? _timeline;
  StreamSubscription<List<TimelineChange>>? _sub;
  StreamSubscription<List<String>>? _typingSub;
  StreamSubscription<List<ImagePack>>? _packsSub;

  /// Names of the people typing right now (not the user).
  List<String> typing = const [];

  // The user's own typing notice: sent while writing, refreshed every few
  // seconds, withdrawn on send, on clearing the text, or after a pause.
  bool _typingSent = false;
  DateTime _typingSentAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _typingIdle;
  static const _typingRefresh = Duration(seconds: 3);
  static const _typingPause = Duration(seconds: 5);

  /// Oldest first.
  final List<TimelineRow> rows = [];
  bool loaded = false;
  bool loadingOlder = false;

  /// The last try to load older messages failed (it's retried by itself).
  bool olderFailed = false;
  bool reachedStart = false;
  String? error;
  ComposerMode mode = const Composing();

  /// Custom emoji and sticker packs usable here, in priority order.
  List<ImagePack> packs = const [];

  /// Shortcode → custom emoji; the first pack with a shortcode wins, as when sending.
  Map<String, PackItem> emotes = const {};

  /// Image URL → shortcode of every pack image here, to name custom reactions.
  Map<String, String> imageNames = const {};

  bool _disposed = false;

  // Loading older messages again after it failed (network): nothing else would
  // ask on a chat too short to scroll.
  Timer? _olderRetry;
  int _olderFailures = 0;

  // Quoted messages not in the loaded timeline come from the server, once per
  // reply; after a failure again with the next change, but not within a minute.
  final _repliesAsked = <String, DateTime>{};
  static const _replyRetry = Duration(minutes: 1);

  /// Whether the timeline was opened (it may still be loading its first items).
  bool get opened => _timeline != null;

  /// Opens the chat again after it failed to open (e.g. it took too long).
  void retryOpen() {
    if (_timeline != null || error == null) return;
    error = null;
    _notify();
    _open();
  }

  Future<void> _open() async {
    try {
      final t = await client.openTimeline(roomId: roomId);
      if (_disposed) return;
      _timeline = t;
      _loadPacks(t);
      // Packs added or edited while the chat is open (e.g. by a sticker bot).
      _packsSub = t.watchPacks().listen(
        _setPacks,
        onError: (Object e) => debugPrint('watching packs failed: $e'),
      );
      _typingSub = t.watchTyping().listen((names) {
        typing = names;
        _notify();
      }, onError: (Object e) => debugPrint('typing: $e'));
      _sub = t.watch().listen(
        _apply,
        onError: (Object e) {
          error = '$e';
          _notify();
        },
      );
    } catch (e) {
      error = '$e';
      _notify();
    }
  }

  void _apply(List<TimelineChange> changes) {
    for (final c in changes) {
      switch (c.op) {
        case ChangeOp.reset:
          rows
            ..clear()
            ..addAll(c.items);
        case ChangeOp.append:
          rows.addAll(c.items);
        case ChangeOp.clear:
          rows.clear();
        case ChangeOp.pushFront:
          rows.insert(0, c.items.single);
        case ChangeOp.pushBack:
          rows.add(c.items.single);
        case ChangeOp.popFront:
          rows.removeAt(0);
        case ChangeOp.popBack:
          rows.removeLast();
        case ChangeOp.insert:
          rows.insert(c.index, c.items.single);
        case ChangeOp.replace:
          rows[c.index] = c.items.single;
        case ChangeOp.remove:
          rows.removeAt(c.index);
        case ChangeOp.truncate:
          rows.length = c.index;
      }
    }
    if (rows.any((r) => r.kind == RowKind.timelineStart)) reachedStart = true;
    _loadQuotes();
    if (!loaded) {
      loaded = true;
      Perf.mark('chat shown', _opened, extra: ' (${rows.length} rows)');
      // A fresh chat may show only a few messages; fill the screen.
      if (_messageCount < 20) loadOlder();
    }
    _notify();
  }

  void _loadQuotes() {
    final t = _timeline;
    if (t == null) return;
    final now = DateTime.now();
    for (final r in rows) {
      final m = r.message;
      if (m == null || m.reply == null || m.reply!.text != null) continue;
      final asked = _repliesAsked[m.key];
      if (asked != null && now.difference(asked) < _replyRetry) continue;
      _repliesAsked[m.key] = now;
      // The quote arrives as a change of this row.
      t
          .loadReplyDetails(key: m.key)
          .catchError(
            (Object e) => debugPrint('loading quoted message failed: $e'),
          );
    }
  }

  int get _messageCount => rows.where((r) => r.kind == RowKind.message).length;

  /// Reloads packs (e.g. when the picker opens: packs may have been added since).
  Future<void> refreshPacks() async {
    final t = _timeline;
    if (t != null) await _loadPacks(t, refresh: true);
  }

  Future<void> _loadPacks(ChatTimeline t, {bool refresh = false}) async {
    try {
      final started = Stopwatch()..start();
      final loaded = refresh ? await t.refreshPacks() : await t.packs();
      Perf.mark(
        refresh ? 'packs refreshed' : 'packs ready',
        started,
        extra: ' (${loaded.length} packs)',
      );
      _setPacks(loaded);
    } catch (e) {
      debugPrint('loading packs failed: $e');
    }
  }

  void _setPacks(List<ImagePack> loaded) {
    if (_disposed) return;
    packs = loaded;
    final table = <String, PackItem>{};
    for (final p in packs) {
      for (final i in p.items.where((i) => i.emoticon)) {
        table.putIfAbsent(i.shortcode, () => i);
      }
    }
    emotes = table;
    imageNames = {
      for (final p in packs.reversed)
        for (final i in p.items) i.url: i.shortcode,
    };
    _notify();
  }

  /// Custom emoji matching [query] for `:shortcode` completion: exact match first,
  /// then prefix matches, then the rest, each alphabetical.
  List<PackItem> suggest(String query, {int limit = 8}) {
    final q = query.toLowerCase();
    int rank(PackItem i) {
      final c = i.shortcode.toLowerCase();
      return c == q ? 0 : (c.startsWith(q) ? 1 : 2);
    }

    final hits =
        emotes.values
            .where((i) => i.shortcode.toLowerCase().contains(q))
            .toList()
          ..sort((a, b) {
            final r = rank(a).compareTo(rank(b));
            return r != 0 ? r : a.shortcode.compareTo(b.shortcode);
          });
    return hits.take(limit).toList();
  }

  /// The chat's members, for `@` completion: loaded when first asked for
  /// (that also puts them where sending finds them, to turn `@Name`s into
  /// mentions).
  List<Member>? members;
  bool _membersLoading = false;

  void loadMembers() {
    if (members != null || _membersLoading) return;
    _membersLoading = true;
    client
        .roomMembers(roomId: roomId)
        .then((m) {
          if (_disposed) return;
          members = m;
          _notify();
        })
        .catchError((Object e) => debugPrint('members: $e'))
        .whenComplete(() => _membersLoading = false);
  }

  /// The user may notify everyone with `@room` (moderators and up, by the
  /// usual power levels; the server enforces the real ones).
  bool get mayMentionRoom {
    final own = client.userId();
    final me = members?.where((m) => m.userId == own).firstOrNull;
    return me != null && me.role != Role.member;
  }

  /// Members (not the user) matching [query] for `@` completion: name start
  /// first, then ID start, then a word of the name, then the rest.
  List<Member> suggestPeople(String query, {int limit = 6}) {
    final own = client.userId();
    final q = query.toLowerCase();
    int? rank(Member m) {
      final name = (m.displayName ?? '').toLowerCase();
      final id = m.userId.substring(1).toLowerCase();
      if (name.startsWith(q)) return 0;
      if (id.startsWith(q)) return 1;
      if (name.split(' ').any((w) => w.startsWith(q))) return 2;
      if (name.contains(q) || id.contains(q)) return 3;
      return null;
    }

    final hits =
        [
          for (final m in members ?? const <Member>[])
            if (m.userId != own)
              if (rank(m) case final r?) (r, m),
        ]..sort((a, b) {
          final r = a.$1.compareTo(b.$1);
          return r != 0 ? r : mentionText(a.$2).compareTo(mentionText(b.$2));
        });
    return [for (final (_, m) in hits.take(limit)) m];
  }

  /// What the composer inserts for [m]: `@Name`, or the user ID when there's no
  /// name or someone else has the same one (sending turns either into a
  /// mention).
  String mentionText(Member m) {
    final name = m.displayName?.trim() ?? '';
    final shared =
        members?.where((o) => o.displayName?.trim() == name).length ?? 0;
    return name.isEmpty || shared > 1 ? m.userId : '@$name';
  }

  /// The `@Name`s the composer shows as mentions.
  Set<String> get mentionNames => {
    for (final m in members ?? const <Member>[]) mentionText(m),
  };

  Future<void> sendSticker(PackItem sticker) async =>
      _timeline?.sendSticker(sticker: sticker);

  /// Changes not yet reflected in [packs]: the server list updates locally only
  /// with the next sync, so the UI shows the user's choice right away.
  final _everywhere = <String, bool>{};

  static String _packKey(ImagePack p) => '${p.roomId}|${p.stateKey}';

  bool isEverywhere(ImagePack p) => _everywhere[_packKey(p)] ?? p.everywhere;

  /// Offers a room pack in all the user's chats, or only in its own room again.
  Future<void> setPackEverywhere(ImagePack p, bool enabled) async {
    final roomId = p.roomId, stateKey = p.stateKey;
    if (roomId == null || stateKey == null) return;
    final key = _packKey(p);
    _everywhere[key] = enabled;
    _notify();
    try {
      await client.setPackEverywhere(
        roomId: roomId,
        stateKey: stateKey,
        legacy: p.legacy,
        enabled: enabled,
      );
    } catch (e) {
      _everywhere.remove(key);
      _notify();
      rethrow;
    }
  }

  /// Sends copies of [messages] to the chat [roomId]; how many went.
  Future<int> forward(List<ChatMessage> messages, String roomId) async {
    final t = _timeline;
    if (t == null) return 0;
    return t.forward(keys: [for (final m in messages) m.key], roomId: roomId);
  }

  /// Loads a page of older messages; while one is loading, waits for it.
  Future<void> loadOlder() {
    if (loadingOlder) return _olderLoad ?? Future.value();
    return _olderLoad = _loadOlder();
  }

  Future<void>? _olderLoad;

  Future<void> _loadOlder() async {
    final t = _timeline;
    if (t == null || reachedStart) return;
    loadingOlder = true;
    _notify();
    _olderRetry?.cancel();
    try {
      reachedStart = await t.loadOlder(count: 30);
      _olderFailures = 0;
      olderFailed = false;
    } catch (e) {
      debugPrint('load older failed: $e');
      olderFailed = true;
      if (!_disposed) {
        // 2, 4, 8, 16, then every 30 s while the chat is open.
        final wait = Duration(seconds: min(30, 2 << _olderFailures));
        _olderFailures++;
        _olderRetry = Timer(wait, loadOlder);
      }
    } finally {
      loadingOlder = false;
      _notify();
    }
  }

  /// Sends, replies or saves an edit depending on [mode].
  /// Call on every change of the composer text.
  void userTyped(String text) {
    final t = _timeline;
    if (t == null) return;
    if (text.trim().isEmpty) return stopTyping();
    _typingIdle?.cancel();
    _typingIdle = Timer(_typingPause, stopTyping);
    final now = DateTime.now();
    if (_typingSent && now.difference(_typingSentAt) < _typingRefresh) return;
    _typingSent = true;
    _typingSentAt = now;
    t
        .setTyping(typing: true)
        .catchError((Object e) => debugPrint('typing: $e'));
  }

  void stopTyping() {
    _typingIdle?.cancel();
    if (!_typingSent) return;
    _typingSent = false;
    _timeline
        ?.setTyping(typing: false)
        .catchError((Object e) => debugPrint('typing: $e'));
  }

  /// Sends [body] as a new message, whatever the composer is doing.
  Future<void> sendPlain(String body) async {
    final t = _timeline;
    if (t == null) throw StateError('the chat is still loading');
    await t.sendText(body: body);
  }

  Future<void> submit(String text) async {
    stopTyping();
    final t = _timeline;
    final body = text.trim();
    if (t == null || body.isEmpty) return;
    final current = mode;
    mode = const Composing();
    _notify();
    switch (current) {
      case Composing():
        await t.sendText(body: body);
      case Replying(:final message):
        await t.sendText(body: body, replyTo: message.key);
      case Editing(:final message):
        if (body != message.text) {
          await t.editText(key: message.key, body: body);
        }
    }
  }

  /// A video being made smaller before it's sent: progress 0..1 (null while
  /// unknown), or null when nothing is being prepared.
  final preparing = ValueNotifier<({double? progress})?>(null);

  /// Sends files (photos become images), the [caption] with the first one, as a
  /// reply if one is being written. Each appears right away and uploads after;
  /// videos first get smaller (where the platform can), unless
  /// [originalQuality]. Photos are made smaller by Rust.
  ///
  /// [allowSize] gets the (estimated) bytes to upload once they're known and
  /// may refuse (big uploads over mobile data); then nothing is sent and this
  /// returns false.
  Future<bool> sendFiles(
    List<String> paths, {
    String? caption,
    bool originalQuality = false,
    Future<bool> Function(int bytes)? allowSize,
  }) async {
    final t = _timeline;
    if (t == null || paths.isEmpty) return false;
    // Videos first: only then is the size known.
    final ready = <String>[
      for (final p in paths)
        looksLikeVideo(p) && !originalQuality ? await _compressVideo(p) : p,
    ];
    if (allowSize != null &&
        !await allowSize(uploadEstimate(ready, originalQuality))) {
      return false;
    }
    final current = mode;
    final replyTo = current is Replying ? current.message.key : null;
    if (current is Replying) {
      mode = const Composing();
      _notify();
    }
    final text = caption?.trim();
    for (final (i, path) in ready.indexed) {
      final video = looksLikeVideo(path);
      // Rust can't decode video: the player finds size, length and a frame.
      final preview = video || looksLikeAudio(path)
          ? await PlayerPlatform.probe(path, video: video)
          : null;
      await t.sendFile(
        path: path,
        caption: i == 0 && text != null && text.isNotEmpty ? text : null,
        replyTo: i == 0 ? replyTo : null,
        preview: preview,
        originalQuality: originalQuality,
      );
    }
    return true;
  }

  /// A smaller copy of the video at [path]; the video itself if that fails or
  /// the platform can't (it still gets sent).
  Future<String> _compressVideo(String path) async {
    final compress = VideoCompression.compress;
    if (compress == null) return path;
    preparing.value = (progress: null);
    try {
      return await compress(path, (p) {
        if (!_disposed) preparing.value = (progress: p);
      });
    } catch (e) {
      debugPrint('video sent as it is, compressing failed: $e');
      return path;
    } finally {
      if (!_disposed) preparing.value = null;
    }
  }

  void replyTo(ChatMessage m) {
    mode = Replying(m);
    _notify();
  }

  void edit(ChatMessage m) {
    mode = Editing(m);
    _notify();
  }

  void cancelMode() {
    mode = const Composing();
    _notify();
  }

  /// [reaction] is an emoji, or a custom emoji's URL with its [shortcode].
  Future<void> react(
    ChatMessage m,
    String reaction, {
    String? shortcode,
  }) async => _timeline?.toggleReaction(
    key: m.key,
    reaction: reaction,
    shortcode: shortcode,
  );

  Future<void> delete(ChatMessage m) async => _timeline?.delete(key: m.key);

  /// Messages of this chat on this device containing every word of [query],
  /// newest first (see `ChatTimeline.search`).
  Future<List<SearchHit>> search(String query) async =>
      await _timeline?.search(query: query) ?? const [];

  Future<void> markRead() async {
    try {
      await _timeline?.markRead();
    } catch (e) {
      debugPrint('mark read failed: $e');
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _olderRetry?.cancel();
    _sub?.cancel();
    _typingSub?.cancel();
    _packsSub?.cancel();
    _timeline?.close();
    stopTyping();
    preparing.dispose();
    super.dispose();
  }
}

/// About what uploading [paths] costs: their sizes, photos in standard quality
/// counted as at most 1.5 MB (Rust makes them that small; GIFs stay).
int uploadEstimate(List<String> paths, bool originalQuality) {
  var total = 0;
  for (final p in paths) {
    var size = 0;
    try {
      size = File(p).lengthSync();
    } on FileSystemException {
      continue;
    }
    if (!originalQuality && canEditPhoto(p)) {
      size = size < 1500000 ? size : 1500000;
    }
    total += size;
  }
  return total;
}
