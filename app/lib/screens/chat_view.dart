import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/timeline.dart';
import '../state/call.dart';
import '../state/media_player.dart';
import '../state/share.dart';
import '../state/timeline_controller.dart';
import '../theme.dart';
import '../widgets/avatar.dart';
import '../widgets/chat_search.dart';
import '../widgets/composer.dart';
import '../widgets/image_viewer.dart';
import '../widgets/message_bubble.dart';
import '../widgets/time_format.dart';
import 'call_screen.dart';
import 'forward.dart';
import 'profile_screen.dart';
import 'room_info_screen.dart';

/// Messages from the same sender within this gap are grouped into one run.
const _groupGap = Duration(minutes: 5);

/// An open chat: header, messages and composer. Used as the right pane on wide
/// screens and inside [ChatScreen] on phones.
class ChatView extends StatefulWidget {
  const ChatView({
    super.key,
    required this.client,
    required this.room,
    this.showBack = false,
    this.onOpenRoom,
    this.onLeft,
    this.shared,
    this.chats,
  });

  final TesseraClient client;
  final ChatListEntry room;

  /// The chats to forward messages to (the chat list as it is now).
  final List<ChatListEntry> Function()? chats;

  /// Files shared from another app, sent here after the user confirms them.
  final ShareRequest? shared;

  /// Opens another chat, e.g. a direct chat started from someone's profile.
  final void Function(String roomId)? onOpenRoom;

  /// The user left this chat (from its info screen).
  final VoidCallback? onLeft;

  /// Phones show a back arrow; the desktop sidebar doesn't need one.
  final bool showBack;

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  late TimelineController _c;
  late final String _ownUserId = widget.client.userId();
  final _scroll = ScrollController();
  String? _lastNewestKey;

  /// The messages on screen (built), by key: where a jump can scroll to.
  final _anchors = <String, BuildContext>{};

  /// A message just jumped to, lit up for a moment.
  String? _highlighted;
  Timer? _highlightTimer;
  bool _jumping = false;

  /// Searching this chat's messages: the header is a search field and the
  /// results lie over the messages.
  bool _searching = false;
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  int _searchRun = 0;

  /// What the search found; `null` while it runs.
  List<SearchHit>? _hits;
  String? _searchError;

  void _openSearch() {
    setState(() {
      _selected.clear();
      _searching = true;
    });
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    _searchDebounce?.cancel();
    _searchRun++;
    _searchText.clear();
    setState(() {
      _searching = false;
      _hits = null;
      _searchError = null;
    });
  }

  void _onSearchText() {
    _searchDebounce?.cancel();
    final query = _searchText.text.trim();
    if (query.isEmpty) {
      _searchRun++;
      if (_hits != null || _searchError != null) {
        setState(() {
          _hits = null;
          _searchError = null;
        });
      }
      return;
    }
    _searchDebounce = Timer(
      const Duration(milliseconds: 250),
      () => _search(query),
    );
  }

  Future<void> _search(String query) async {
    final run = ++_searchRun;
    setState(() {
      _hits = null;
      _searchError = null;
    });
    try {
      final hits = await _c.search(query);
      if (mounted && run == _searchRun) setState(() => _hits = hits);
    } catch (e) {
      if (mounted && run == _searchRun) setState(() => _searchError = '$e');
    }
  }

  /// A search hit was tapped: back to the chat, scrolled to the message.
  void _openHit(SearchHit hit) {
    _closeSearch();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _jumpTo(
        hit.key,
        maxPages: _searchJumpPages,
        notFound: 'Couldn’t find this message in the chat',
      );
    });
  }

  /// Keys of the selected messages (to forward, share or copy them together).
  final _selected = <String>{};

  /// Selects [messages], or unselects them if they all are (a gallery
  /// comes as one unit).
  void _toggleSelected(List<ChatMessage> messages) => setState(() {
    final keys = [for (final m in messages) m.key];
    if (keys.every(_selected.contains)) {
      _selected.removeAll(keys);
    } else {
      _selected.addAll(keys);
    }
  });

  /// The selected messages still in the chat, oldest first.
  List<ChatMessage> get _selectedMessages => [
    for (final r in _c.rows)
      if (r.message case final m? when _selected.contains(m.key)) m,
  ];

  void _forward(List<ChatMessage> messages) {
    final chats = widget.chats;
    if (chats == null) return;
    setState(_selected.clear);
    forwardMessages(
      context,
      controller: _c,
      messages: messages,
      rooms: chats(),
      onOpenRoom: widget.onOpenRoom,
    );
  }

  void _share(List<ChatMessage> messages) {
    setState(_selected.clear);
    shareMessages(context, messages);
  }

  @override
  void initState() {
    super.initState();
    _open();
    _scroll.addListener(_maybeLoadOlder);
    _searchText.addListener(_onSearchText);
    HardwareKeyboard.instance.addHandler(_searchKey);
  }

  /// Ctrl+F (Cmd+F) opens the search wherever the focus is (after picking a
  /// chat it's still in the list), unless something lies over the chat.
  bool _searchKey(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.keyF) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (!(keys.isControlPressed || keys.isMetaPressed) ||
        keys.isShiftPressed ||
        keys.isAltPressed) {
      return false;
    }
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    _openSearch();
    return true;
  }

  void _open() {
    _c = TimelineController(client: widget.client, roomId: widget.room.id)
      ..addListener(_onChange);
    _lastNewestKey = null;
    _selected.clear();
  }

  @override
  void didUpdateWidget(ChatView old) {
    super.didUpdateWidget(old);
    if (old.room.id != widget.room.id) {
      _c
        ..removeListener(_onChange)
        ..dispose();
      if (_searching) _closeSearch();
      _open();
    }
  }

  @override
  void dispose() {
    // A voice message playing in this chat stops with it.
    NowPlaying.stop();
    _c
      ..removeListener(_onChange)
      ..dispose();
    _scroll.dispose();
    _highlightTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_searchKey);
    _searchDebounce?.cancel();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// At most this many pages of older messages are loaded looking for a
  /// quoted message (30 each).
  static const _jumpPages = 30;

  /// A search hit was found on this device, so it is in the local cache:
  /// look much further back for it.
  static const _searchJumpPages = 1000;

  /// Scrolls to the message [key] (a reply's original, a search hit) and
  /// lights it up, loading older messages until it's there.
  Future<void> _jumpTo(
    String key, {
    int maxPages = _jumpPages,
    String notFound = 'Couldn’t find the original message',
  }) async {
    if (_jumping) return;
    _jumping = true;
    try {
      var pages = 0;
      for (var step = 0; step < 400 + 2 * maxPages && mounted; step++) {
        final anchor = _anchors[key];
        if (anchor != null && anchor.mounted) {
          await Scrollable.ensureVisible(
            anchor,
            alignment: 0.5,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
          );
          _highlight(key);
          return;
        }
        if (!_scroll.hasClients) return;
        final pos = _scroll.position;
        final rows = _c.rows;
        final index = rows.indexWhere((r) => r.message?.key == key);
        // The list is reversed: older messages are at higher offsets.
        final bool older;
        if (index < 0) {
          older = true;
        } else {
          final shown = [
            for (final k in _anchors.keys)
              rows.indexWhere((r) => r.message?.key == k),
          ].where((i) => i >= 0);
          older = shown.isEmpty || index < shown.reduce(min);
        }
        if (older && pos.pixels >= pos.maxScrollExtent) {
          if (index >= 0 || _c.reachedStart || pages >= maxPages) break;
          pages++;
          await _c.loadOlder();
          if (_c.olderFailed) break;
        } else if (index < 0) {
          // Not loaded yet: straight to the oldest end, to load more.
          _scroll.jumpTo(pos.maxScrollExtent);
        } else {
          final by = pos.viewportDimension * 0.8;
          _scroll.jumpTo(
            (older ? pos.pixels + by : pos.pixels - by).clamp(
              pos.minScrollExtent,
              pos.maxScrollExtent,
            ),
          );
        }
        if (!mounted) return;
        await WidgetsBinding.instance.endOfFrame;
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(notFound)));
      }
    } finally {
      _jumping = false;
    }
  }

  void _highlight(String key) {
    if (!mounted) return;
    setState(() => _highlighted = key);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _highlighted = null);
    });
  }

  void _onChange() {
    // A new newest message while the chat is open: it has been seen.
    final key = _c.rows.reversed
        .map((r) => r.message?.key)
        .nonNulls
        .firstOrNull;
    if (key != null && key != _lastNewestKey) {
      _lastNewestKey = key;
      _c.markRead();
    }
    setState(() {});
  }

  /// The list is reversed (newest at the bottom, offset 0), so "older" is the far end.
  void _maybeLoadOlder() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels > pos.maxScrollExtent - 600) _c.loadOlder();
  }

  void _openInfo() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => RoomInfoScreen(
        client: widget.client,
        roomId: widget.room.id,
        onOpenRoom: widget.onOpenRoom,
        onLeft: widget.onLeft,
      ),
    ),
  );

  void _openUser(String userId) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ProfileScreen(
        client: widget.client,
        userId: userId,
        roomId: widget.room.id,
        onOpenRoom: widget.onOpenRoom,
      ),
    ),
  );

  /// Starts or joins this chat's call and shows it.
  Future<void> _call({required bool video}) async {
    // Joining works through the caller's call service; starting needs our own.
    if (widget.room.callParticipants == 0) {
      final available = await widget.client.callsAvailable().catchError((
        Object e,
      ) {
        debugPrint('call service unknown: $e');
        return true; // let joining find out and say why
      });
      if (!mounted) return;
      if (!available) return _noCallService();
    }
    final call = CallController.start(
      client: widget.client,
      roomId: widget.room.id,
      roomName: widget.room.name,
      video: video,
    );
    CallScreen.open(context, call);
  }

  /// Our server can't start calls: says so, and in a direct chat offers to ask
  /// the other one to call instead (their call then works for us too).
  Future<void> _noCallService() async {
    final server = widget.client.userId().split(':').skip(1).join(':');
    final other = widget.room.isDirect && widget.room.name.isNotEmpty
        ? widget.room.name
        : null;
    final ask = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Your server can’t start calls'),
        content: Text(
          '$server has no call service (LiveKit) set up, so calls can’t start '
          'from this account. Calls that others start still work: '
          '${other ?? 'when someone else here'} calls you, you can answer.\n\n'
          'The server’s admin can enable calls by setting up LiveKit for '
          'MatrixRTC.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Close'),
          ),
          if (other != null)
            FilledButton(
              key: const ValueKey('ask-to-call'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text('Ask $other to call'),
            ),
        ],
      ),
    );
    if (ask != true) return;
    try {
      await _c.sendPlain(
        'I’d like to call you, but my server can’t start calls yet. '
        'Could you call me?',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Couldn’t send: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final room = widget.room;
    final selecting = _selected.isNotEmpty;
    return PopScope(
      // Back ends the selection or the search first.
      canPop: !selecting && !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selecting) {
          setState(_selected.clear);
        } else if (_searching) {
          _closeSearch();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          if (_searching)
            const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
        },
        child: Scaffold(
          appBar: selecting
              ? _selectionBar(context)
              : _searching
              ? _searchBar(context)
              : AppBar(
                  automaticallyImplyLeading: widget.showBack,
                  titleSpacing: widget.showBack ? 0 : 16,
                  title: InkWell(
                    key: const ValueKey('chat-header'),
                    onTap: _openInfo,
                    borderRadius: BorderRadius.circular(8),
                    child: Row(
                      children: [
                        InitialsAvatar(
                          name: room.name,
                          seed: room.id,
                          size: 36,
                          image: room.avatarUrl,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            room.name.isEmpty ? 'Unnamed chat' : room.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    IconButton(
                      key: const ValueKey('chat-search-open'),
                      tooltip: 'Search this chat',
                      onPressed: _openSearch,
                      icon: const Icon(Icons.search),
                    ),
                    if (room.callParticipants > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: FilledButton.icon(
                          key: const ValueKey('join-call'),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF2E7D32),
                            // The theme's buttons are full width.
                            minimumSize: const Size(0, 40),
                          ),
                          onPressed: () => _call(video: true),
                          icon: const Icon(Icons.call),
                          label: Text('Join · ${room.callParticipants}'),
                        ),
                      )
                    else if (!room.isInvite) ...[
                      IconButton(
                        key: const ValueKey('voice-call'),
                        tooltip: 'Voice call',
                        onPressed: () => _call(video: false),
                        icon: const Icon(Icons.call_outlined),
                      ),
                      IconButton(
                        key: const ValueKey('video-call'),
                        tooltip: 'Video call',
                        onPressed: () => _call(video: true),
                        icon: const Icon(Icons.videocam_outlined),
                      ),
                      const SizedBox(width: 4),
                    ],
                  ],
                  shape: Border(
                    bottom: BorderSide(
                      color: theme.dividerColor.withValues(alpha: 0.4),
                    ),
                  ),
                ),
          backgroundColor: TesseraColors.of(context).chatBackground,
          body: Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _Grid(TesseraColors.of(context).chatGrid),
                          child: RepaintBoundary(child: _messages(context)),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: ListenableBuilder(
                        listenable: _searchText,
                        builder: (context, _) =>
                            _searching && _searchText.text.trim().isNotEmpty
                            ? ChatSearchResults(
                                query: _searchText.text,
                                hits: _hits,
                                error: _searchError,
                                onOpen: _openHit,
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ],
                ),
              ),
              // Kept (with its draft) while searching, just not shown.
              Visibility(
                visible: !_searching,
                maintainState: true,
                child: Composer(
                  controller: _c,
                  shared: widget.shared?.roomId == widget.room.id
                      ? widget.shared
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The header while searching: a search field, back closes it.
  PreferredSizeWidget _searchBar(BuildContext context) {
    final theme = Theme.of(context);
    return AppBar(
      leading: IconButton(
        key: const ValueKey('chat-search-close'),
        tooltip: 'Close search',
        onPressed: _closeSearch,
        icon: const Icon(Icons.arrow_back),
      ),
      titleSpacing: 0,
      title: ChatSearchField(controller: _searchText, focus: _searchFocus),
      shape: Border(
        bottom: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
    );
  }

  /// The app bar while messages are selected: how many, and what to do with
  /// them.
  PreferredSizeWidget _selectionBar(BuildContext context) {
    final messages = _selectedMessages;
    final theme = Theme.of(context);
    return AppBar(
      leading: IconButton(
        tooltip: 'Cancel selection',
        onPressed: () => setState(_selected.clear),
        icon: const Icon(Icons.close),
      ),
      title: Text('${messages.length} selected'),
      actions: [
        IconButton(
          tooltip: 'Copy',
          onPressed: messages.isEmpty
              ? null
              : () {
                  copyMessages(context, messages);
                  setState(_selected.clear);
                },
          icon: const Icon(Icons.copy_outlined),
        ),
        if (ShareOut.available)
          IconButton(
            tooltip: 'Share',
            onPressed: messages.isNotEmpty && messages.every(canShare)
                ? () => _share(messages)
                : null,
            icon: const Icon(Icons.share_outlined),
          ),
        if (widget.chats != null)
          IconButton(
            tooltip: 'Forward',
            onPressed: messages.isNotEmpty && messages.every(canForward)
                ? () => _forward(messages)
                : null,
            icon: const Icon(Icons.shortcut_outlined),
          ),
        const SizedBox(width: 4),
      ],
      shape: Border(
        bottom: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
    );
  }

  Widget _messages(BuildContext context) {
    if (_c.error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Could not open this chat.\n${_c.error}',
                textAlign: TextAlign.center,
              ),
              // Only while nothing is open: a failed stream can't restart.
              if (!_c.opened) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const ValueKey('retry-open'),
                  onPressed: _c.retryOpen,
                  // The theme's buttons are full width.
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                  ),
                  child: const Text('Try again'),
                ),
              ],
            ],
          ),
        ),
      );
    }
    if (!_c.loaded) return const Center(child: CircularProgressIndicator());

    final rows = _c.rows;
    final actions = MessageActions(
      onReply: _c.replyTo,
      onReact: (m, r, {shortcode}) => _c.react(m, r, shortcode: shortcode),
      packs: () => _c.packs,
      imageNames: _c.imageNames,
      onEdit: _c.edit,
      onDelete: (m) => _confirmDelete(context, m),
      onOpenUser: _openUser,
      onOpenReply: _jumpTo,
      onForward: widget.chats == null ? null : (m) => _forward([m]),
      onShare: ShareOut.available ? (m) => _share([m]) : null,
      onSelect: _toggleSelected,
      selecting: _selected.isNotEmpty,
    );
    final showSender = !widget.room.isDirect;
    final read = _readByOthers(rows);
    final galleries = _galleries(rows);
    // +1 for the "loading older" / "start of chat" footer at the top.
    final list = ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: rows.length + 1,
      itemBuilder: (context, i) {
        if (i == rows.length) {
          return _Top(
            loading: _c.loadingOlder,
            failed: _c.olderFailed,
            reachedStart: _c.reachedStart,
            onRetry: _c.loadOlder,
          );
        }
        final index = rows.length - 1 - i;
        final row = rows[index];
        return KeyedSubtree(
          key: ValueKey(row.id),
          child: switch (row.kind) {
            RowKind.dayDivider => _DayDivider(
              DateTime.fromMillisecondsSinceEpoch(row.timestamp.toInt()),
            ),
            RowKind.readMarker => const SizedBox.shrink(),
            RowKind.timelineStart => const SizedBox.shrink(),
            RowKind.message => _message(
              rows,
              index,
              galleries[index],
              actions: actions,
              showSender: showSender,
              read: read,
            ),
          },
        );
      },
    );
    return ChatImages(
      images: () => [
        for (final row in _c.rows)
          if (row.message case final m?
              when m.kind == MessageKind.image && m.media != null)
            m,
      ],
      child: list,
    );
  }

  /// The bubble for the message in row [index]; a gallery shows in the row of
  /// its newest message ([span] = its first and last row), its other rows
  /// stay empty.
  Widget _message(
    List<TimelineRow> rows,
    int index,
    (int, int)? span, {
    required MessageActions actions,
    required bool showSender,
    required List<bool> read,
  }) {
    final (start, end) = span ?? (index, index);
    if (index != end) return const SizedBox.shrink();
    final items = [for (var k = start; k <= end; k++) rows[k].message!];
    final keys = [for (final m in items) m.key];
    return _Anchor(
      keys: keys,
      anchors: _anchors,
      highlighted: keys.contains(_highlighted),
      child: MessageBubble(
        message: items.last,
        gallery: span == null ? null : items,
        timestamp: DateTime.fromMillisecondsSinceEpoch(
          rows[end].timestamp.toInt(),
        ),
        first: !_sameRun(rows, start - 1, start),
        last: !_sameRun(rows, end, end + 1),
        showSender: showSender,
        actions: actions,
        ownUserId: _ownUserId,
        readByOthers: read[end],
        showReaders: showSender,
        selected: keys.every(_selected.contains),
      ),
    );
  }

  /// Photos and videos from one sender within this time of the first are
  /// shown together, as a gallery.
  static const _galleryGap = Duration(minutes: 2);

  /// For each row in a gallery: the gallery's first and last row. Only
  /// photos and videos next to each other join, and only the first may have
  /// a caption or be a reply (as Tessera sends several files).
  static List<(int, int)?> _galleries(List<TimelineRow> rows) {
    final spans = List<(int, int)?>.filled(rows.length, null);
    bool media(ChatMessage? m) =>
        m != null &&
        m.media != null &&
        (m.kind == MessageKind.image || m.kind == MessageKind.video);
    var i = 0;
    while (i < rows.length) {
      final first = rows[i].message;
      if (!media(first)) {
        i++;
        continue;
      }
      var end = i;
      while (end + 1 < rows.length) {
        final next = rows[end + 1].message;
        if (!media(next) ||
            next!.senderId != first!.senderId ||
            next.caption != null ||
            next.reply != null ||
            (rows[end + 1].timestamp - rows[i].timestamp).toInt() >
                _galleryGap.inMilliseconds) {
          break;
        }
        end++;
      }
      if (end > i) {
        for (var k = i; k <= end; k++) {
          spans[k] = (i, end);
        }
      }
      i = end + 1;
    }
    return spans;
  }

  /// For each row: whether someone else has read up to it. A receipt on a later
  /// message counts, and so does a later message from someone else (they read
  /// before replying, and receipts on one's own messages aren't shown).
  static List<bool> _readByOthers(List<TimelineRow> rows) {
    final read = List.filled(rows.length, false);
    var seen = false;
    for (var i = rows.length - 1; i >= 0; i--) {
      final m = rows[i].message;
      if (m != null &&
          (m.readBy.isNotEmpty ||
              (!m.isOwn && m.kind != MessageKind.roomEvent))) {
        seen = true;
      }
      read[i] = seen;
    }
    return read;
  }

  /// Whether rows [a] and [b] (adjacent) are messages in one run from the same sender.
  static bool _sameRun(List<TimelineRow> rows, int a, int b) {
    if (a < 0 || b >= rows.length) return false;
    final x = rows[a], y = rows[b];
    final mx = x.message, my = y.message;
    if (mx == null || my == null) return false;
    if (mx.kind == MessageKind.roomEvent || my.kind == MessageKind.roomEvent) {
      return false;
    }
    final gap = Duration(
      milliseconds: (y.timestamp - x.timestamp).toInt().abs(),
    );
    return mx.senderId == my.senderId && gap < _groupGap;
  }

  Future<void> _confirmDelete(BuildContext context, ChatMessage m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete message?'),
        content: const Text('It will be removed for everyone in this chat.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await _c.delete(m);
  }
}

/// Phone route around [ChatView].
class ChatScreen extends StatelessWidget {
  const ChatScreen({
    super.key,
    required this.client,
    required this.room,
    this.onOpenRoom,
    this.onLeft,
    this.shared,
    this.chats,
  });
  final TesseraClient client;
  final ChatListEntry room;
  final void Function(String roomId)? onOpenRoom;
  final VoidCallback? onLeft;
  final ShareRequest? shared;
  final List<ChatListEntry> Function()? chats;

  @override
  Widget build(BuildContext context) => ChatView(
    client: client,
    room: room,
    showBack: true,
    onOpenRoom: onOpenRoom,
    onLeft: onLeft,
    shared: shared,
    chats: chats,
  );
}

/// Registers a message's place on screen (for jumping to it) and lights it
/// up when it was jumped to.
class _Anchor extends StatefulWidget {
  const _Anchor({
    required this.keys,
    required this.anchors,
    required this.highlighted,
    required this.child,
  });

  /// The messages shown here (several for a gallery).
  final List<String> keys;
  final Map<String, BuildContext> anchors;
  final bool highlighted;
  final Widget child;

  @override
  State<_Anchor> createState() => _AnchorState();
}

class _AnchorState extends State<_Anchor> {
  @override
  void initState() {
    super.initState();
    _add(widget.keys);
  }

  @override
  void didUpdateWidget(_Anchor old) {
    super.didUpdateWidget(old);
    _remove(old.keys);
    _add(widget.keys);
  }

  @override
  void dispose() {
    _remove(widget.keys);
    super.dispose();
  }

  void _add(List<String> keys) {
    for (final key in keys) {
      widget.anchors[key] = context;
    }
  }

  void _remove(List<String> keys) {
    for (final key in keys) {
      if (identical(widget.anchors[key], context)) widget.anchors.remove(key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    // A ColoredBox paints nothing while transparent.
    return TweenAnimationBuilder<double>(
      tween: Tween(end: widget.highlighted ? 0.15 : 0),
      duration: const Duration(milliseconds: 400),
      builder: (context, alpha, child) => ColoredBox(
        color: color.withValues(alpha: alpha),
        child: child,
      ),
      child: widget.child,
    );
  }
}

class _DayDivider extends StatelessWidget {
  const _DayDivider(this.day);
  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(dayLabel(day), style: theme.textTheme.labelMedium),
        ),
      ),
    );
  }
}

class _Top extends StatelessWidget {
  const _Top({
    required this.loading,
    required this.failed,
    required this.reachedStart,
    required this.onRetry,
  });
  final bool loading;
  final bool failed;
  final bool reachedStart;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 56,
      child: Center(
        child: failed
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Couldn’t load older messages',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (loading)
                    const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    TextButton(
                      onPressed: onRetry,
                      child: const Text('Try again'),
                    ),
                ],
              )
            : loading
            ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            : reachedStart
            ? Text(
                'This is the beginning of the chat',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            : null,
      ),
    );
  }
}

/// The fine grid behind the timeline: joints between mosaic tiles.
class _Grid extends CustomPainter {
  _Grid(this.color);
  final Color color;
  static const step = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var x = step; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    // From the bottom, like the timeline, so the composer's edge stays clean.
    for (var y = size.height - step; y > 0; y -= step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_Grid old) => old.color != color;
}
