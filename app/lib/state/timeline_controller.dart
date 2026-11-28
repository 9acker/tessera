import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/timeline.dart';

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

  final TesseraClient client;
  final String roomId;

  ChatTimeline? _timeline;
  StreamSubscription<List<TimelineChange>>? _sub;

  /// Oldest first.
  final List<TimelineRow> rows = [];
  bool loaded = false;
  bool loadingOlder = false;
  bool reachedStart = false;
  String? error;
  ComposerMode mode = const Composing();

  bool _disposed = false;

  Future<void> _open() async {
    try {
      final t = await client.openTimeline(roomId: roomId);
      if (_disposed) return;
      _timeline = t;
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
    if (!loaded) {
      loaded = true;
      // A fresh chat may show only a few messages; fill the screen.
      if (_messageCount < 20) loadOlder();
    }
    _notify();
  }

  int get _messageCount => rows.where((r) => r.kind == RowKind.message).length;

  Future<void> loadOlder() async {
    final t = _timeline;
    if (t == null || loadingOlder || reachedStart) return;
    loadingOlder = true;
    _notify();
    try {
      reachedStart = await t.loadOlder(count: 30);
    } catch (e) {
      debugPrint('load older failed: $e');
    } finally {
      loadingOlder = false;
      _notify();
    }
  }

  /// Sends, replies or saves an edit depending on [mode].
  Future<void> submit(String text) async {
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

  Future<void> react(ChatMessage m, String reaction) async =>
      _timeline?.toggleReaction(key: m.key, reaction: reaction);

  Future<void> delete(ChatMessage m) async => _timeline?.delete(key: m.key);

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
    _sub?.cancel();
    super.dispose();
  }
}
