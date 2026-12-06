import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import '../state/timeline_controller.dart';
import '../state/drafts.dart';
import '../state/files.dart';
import '../state/share.dart';
import '../theme.dart';
import 'attachment_dialog.dart';
import 'data_saver.dart';
import 'emoji_data.dart';
import 'emoji_picker.dart';
import 'mxc_image.dart';

/// Message input. Enter sends and Shift+Enter adds a line; on touch devices the
/// keyboard's newline key adds a line and the button sends.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.controller, this.shared});

  final TimelineController controller;

  /// Files shared from another app, to confirm and send once the chat is open.
  final ShareRequest? shared;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  ComposerMode _shownMode = const Composing();
  bool _pickerOpen = false;

  /// A `:query` the user closed the suggestions for (Escape), so they stay closed.
  String? _dismissedQuery;

  TimelineController get c => widget.controller;

  bool _prefetched = false;
  Timer? _prefetchTimer;

  /// Once the chat's packs are known, warm up the picker's first stickers.
  void _maybePrefetch() {
    if (_prefetched || c.packs.isEmpty) return;
    _prefetched = true;
    // After the chat itself has settled, and only if the picker isn't open yet.
    // Cancelled if the chat closes first.
    _prefetchTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && !_pickerOpen) prefetchPickerStickers(context, c.packs);
    });
  }

  @override
  void initState() {
    super.initState();
    c.addListener(_onMode);
    c.addListener(_maybePrefetch);
    _text.addListener(() {
      setState(() {});
      c.userTyped(_text.text);
      // An edit's text isn't a draft.
      if (c.mode is! Editing) _drafts?.set(c.roomId, _text.text);
    });
    _focus.onKeyEvent = _onKey;
    _takeShared();
  }

  Drafts? _drafts;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final drafts = DraftsScope.maybeOf(context);
    if (drafts == _drafts) return;
    _drafts = drafts;
    // Bring back what was typed when the chat was left, unless a share
    // already filled the field.
    if (_text.text.isEmpty && drafts != null) _setText(drafts.of(c.roomId));
  }

  void _setText(String text) {
    _text.text = text;
    _text.selection = TextSelection.collapsed(offset: text.length);
  }

  @override
  void didUpdateWidget(Composer old) {
    super.didUpdateWidget(old);
    if (widget.shared != old.shared) _takeShared();
  }

  /// A share from another app: its text goes into the field (to edit and
  /// send, or as the files' caption), its files are confirmed and sent.
  void _takeShared() {
    final shared = widget.shared?.take();
    if (shared == null) return;
    final text = shared.text;
    if (text != null && text.isNotEmpty) {
      _text.text = text;
      _text.selection = TextSelection.collapsed(offset: text.length);
    }
    // After the first frame: the dialog needs the chat on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (shared.paths.isNotEmpty) {
        _confirmAndSend(shared.paths);
      } else {
        _focus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    c.removeListener(_onMode);
    c.removeListener(_maybePrefetch);
    _prefetchTimer?.cancel();
    _drafts?.flush();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Entering edit mode fills in the old text; leaving it clears it again.
  void _onMode() {
    final mode = c.mode;
    if (identical(mode, _shownMode)) return;
    final wasEditing = _shownMode is Editing;
    _shownMode = mode;
    if (mode is Editing) {
      _setText(mode.message.text);
    } else if (wasEditing && mode is Composing) {
      // Back to what was typed before the edit.
      _setText(_drafts?.of(c.roomId) ?? '');
    }
    if (mode is! Composing) _focus.requestFocus();
    setState(() {});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final suggestions = _suggestions;
    if (key == LogicalKeyboardKey.escape) {
      if (suggestions.isNotEmpty) {
        setState(() => _dismissedQuery = _shortcodeQuery?.query);
        return KeyEventResult.handled;
      }
      if (_pickerOpen) {
        setState(() => _pickerOpen = false);
        return KeyEventResult.handled;
      }
      if (c.mode is! Composing) {
        c.cancelMode();
        return KeyEventResult.handled;
      }
    }
    final enter =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (suggestions.isNotEmpty &&
        ((enter && !shift) || key == LogicalKeyboardKey.tab)) {
      _complete(suggestions.first);
      return KeyEventResult.handled;
    }
    if (enter && !shift) {
      _send();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The `:sho` being typed just before the cursor, if any (at least 2 letters).
  ({int start, String query})? get _shortcodeQuery {
    final sel = _text.selection;
    if (!sel.isValid || !sel.isCollapsed) return null;
    final before = _text.text.substring(0, sel.baseOffset);
    final m = RegExp(r'(?:^|[\s(]):([A-Za-z0-9_+-]{2,})$').firstMatch(before);
    if (m == null) return null;
    return (start: sel.baseOffset - m.group(1)!.length - 1, query: m.group(1)!);
  }

  /// Custom emoji first (they're what the user set up), then standard ones.
  List<Suggestion> get _suggestions {
    final q = _shortcodeQuery;
    if (q == null || q.query == _dismissedQuery) return const [];
    return [
      for (final item in c.suggest(q.query, limit: 6)) Suggestion.custom(item),
      for (final m in StandardEmoji.suggest(q.query))
        Suggestion.standard(m.emoji, m.shortcode),
    ];
  }

  /// Replaces the `:query` before the cursor with the emoji (or full shortcode).
  void _complete(Suggestion s) {
    final q = _shortcodeQuery;
    if (q == null) return;
    final end = _text.selection.baseOffset;
    final insert = '${s.insert} ';
    final text = _text.text.replaceRange(q.start, end, insert);
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: q.start + insert.length),
    );
    _focus.requestFocus();
  }

  /// Inserts a custom emoji from the picker at the cursor, as `:shortcode:`.
  void _insertCustom(PackItem item) {
    final before = _beforeCursor;
    final pad = before.isEmpty || before.endsWith(' ') || before.endsWith('\n')
        ? ''
        : ' ';
    _insertAtCursor('$pad:${item.shortcode}: ');
  }

  /// Inserts a standard emoji from the picker at the cursor.
  void _insertStandard(String emoji) => _insertAtCursor(emoji);

  String get _beforeCursor {
    final sel = _text.selection;
    return _text.text.substring(0, sel.isValid ? sel.start : _text.text.length);
  }

  void _insertAtCursor(String insert) {
    final sel = _text.selection;
    final at = sel.isValid ? sel.start : _text.text.length;
    final end = sel.isValid ? sel.end : at;
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(at, end, insert),
      selection: TextSelection.collapsed(offset: at + insert.length),
    );
  }

  Future<void> _setEverywhere(ImagePack pack, bool enabled) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await c.setPackEverywhere(pack, enabled);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            enabled
                ? '${pack.name} is now available in all your chats.'
                : '${pack.name} is only available in its own chat now.',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not change ${pack.name}: $e')),
      );
    }
  }

  Future<void> _sendSticker(PackItem sticker) async {
    setState(() => _pickerOpen = false);
    try {
      await c.sendSticker(sticker);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not send sticker: $e')));
      }
    }
  }

  /// Choose files, confirm them with a caption (what's typed so far), send.
  Future<void> _attach() async {
    final List<String> paths;
    try {
      paths = await FilePlatform.pick();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not send the file: $e')));
      }
      return;
    }
    if (paths.isEmpty || !mounted) return;
    await _confirmAndSend(paths);
  }

  Future<void> _confirmAndSend(List<String> paths) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final typed = _text.text;
      final confirmed = await confirmAttachments(
        context,
        paths,
        caption: typed,
      );
      if (confirmed == null) return;
      if (_text.text == typed) _text.clear();
      final sent = await c.sendFiles(
        confirmed.paths,
        caption: confirmed.caption,
        originalQuality: confirmed.originalQuality,
        allowSize: (bytes) => mounted
            ? allowOnMobileData(context, bytes: bytes, sending: true)
            : Future.value(false),
      );
      // Not sent (too big for mobile data): the caption comes back.
      if (!sent && mounted && _text.text.isEmpty) {
        _text.text = confirmed.caption;
      }
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not send the file: $e')),
      );
    } finally {
      if (mounted) _focus.requestFocus();
    }
  }

  Future<void> _send() async {
    final text = _text.text;
    if (text.trim().isEmpty) return;
    _text.clear();
    try {
      await c.submit(text);
    } catch (e) {
      if (!mounted) return;
      _text.text = text; // don't lose what was typed
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not send: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mode = c.mode;
    final canSend = _text.text.trim().isNotEmpty;
    final suggestions = _suggestions;
    return Material(
      color: scheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (c.typing.isNotEmpty) _TypingLine(names: c.typing),
              if (suggestions.isNotEmpty)
                _Suggestions(items: suggestions, onPick: _complete),
              if (mode is! Composing)
                _ModeBanner(mode: mode, onCancel: c.cancelMode),
              ValueListenableBuilder(
                valueListenable: c.preparing,
                builder: (context, preparing, _) => preparing == null
                    ? const SizedBox.shrink()
                    : _PreparingLine(progress: preparing.progress),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: _pickerOpen ? 'Close emoji' : 'Emoji and stickers',
                    isSelected: _pickerOpen,
                    onPressed: () {
                      setState(() => _pickerOpen = !_pickerOpen);
                      if (_pickerOpen) c.refreshPacks();
                    },
                    icon: const Icon(Icons.emoji_emotions_outlined),
                    selectedIcon: const Icon(Icons.keyboard_alt_outlined),
                  ),
                  if (mode is! Editing)
                    IconButton(
                      tooltip: 'Attach photos or files',
                      onPressed: _attach,
                      icon: const Icon(Icons.attach_file),
                    ),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('composer'),
                      controller: _text,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 6,
                      textCapitalization: TextCapitalization.sentences,
                      keyboardType: TextInputType.multiline,
                      decoration: const InputDecoration(
                        hintText: 'Message',
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    style: IconButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(tileRadius),
                      ),
                    ),
                    tooltip: mode is Editing ? 'Save' : 'Send',
                    onPressed: canSend ? _send : null,
                    icon: Icon(
                      mode is Editing ? Icons.check : Icons.send_rounded,
                    ),
                  ),
                ],
              ),
              if (_pickerOpen)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tileRadius),
                    child: EmojiPicker(
                      packs: c.packs,
                      onEmoji: _insertStandard,
                      onCustomEmoji: _insertCustom,
                      onSticker: _sendSticker,
                      isEverywhere: c.isEverywhere,
                      onSetEverywhere: _setEverywhere,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Alice is typing…" above the message field.
class _TypingLine extends StatelessWidget {
  const _TypingLine({required this.names});
  final List<String> names;

  static String text(List<String> names) => switch (names) {
    [final a] => '$a is typing…',
    [final a, final b] => '$a and $b are typing…',
    _ => 'Several people are typing…',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
        child: Text(
          text(names),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
        ),
      ),
    );
  }
}

/// One completion for `:sho`: a custom emoji (inserted as `:shortcode:`) or a
/// standard one (inserted as the character).
class Suggestion {
  Suggestion.custom(PackItem this.item)
    : emoji = null,
      shortcode = item.shortcode;
  Suggestion.standard(String this.emoji, this.shortcode) : item = null;

  final PackItem? item;
  final String? emoji;
  final String shortcode;

  String get insert => emoji ?? ':$shortcode:';
}

/// Matching emoji while typing `:sho`; the first is taken by Enter or Tab.
class _Suggestions extends StatelessWidget {
  const _Suggestions({required this.items, required this.onPick});
  final List<Suggestion> items;
  final void Function(Suggestion) onPick;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            children: [
              for (final (i, item) in items.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 2,
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => onPick(item),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: i == 0
                          ? BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(10),
                            )
                          : null,
                      child: Row(
                        children: [
                          if (item.item case final custom?)
                            MxcImage(
                              transparent: true,
                              handle: custom.url,
                              maxSize: 64,
                              animated: true,
                              width: 24,
                              height: 24,
                              fit: BoxFit.contain,
                              semanticLabel: custom.shortcode,
                            )
                          else
                            Text(
                              item.emoji!,
                              style: const TextStyle(fontSize: 20),
                            ),
                          const SizedBox(width: 6),
                          Text(':${item.shortcode}:'),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeBanner extends StatelessWidget {
  const _ModeBanner({required this.mode, required this.onCancel});
  final ComposerMode mode;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, title, text) = switch (mode) {
      Replying(:final message) => (
        Icons.reply,
        'Replying to ${message.senderName}',
        message.text,
      ),
      Editing(:final message) => (Icons.edit_outlined, 'Editing', message.text),
      Composing() => (Icons.edit, '', ''),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Cancel',
            onPressed: onCancel,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

/// "Making the video smaller…" with its progress, while a video is compressed
/// before sending.
class _PreparingLine extends StatelessWidget {
  const _PreparingLine({required this.progress});
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = progress;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            p == null
                ? 'Making the video smaller…'
                : 'Making the video smaller… ${(p * 100).round()}%',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          LinearProgressIndicator(
            key: const ValueKey('video-progress'),
            value: p,
            borderRadius: BorderRadius.circular(2),
          ),
        ],
      ),
    );
  }
}
