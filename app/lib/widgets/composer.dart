import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../state/timeline_controller.dart';

/// Message input. Enter sends and Shift+Enter adds a line; on touch devices the
/// keyboard's newline key adds a line and the button sends.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.controller});

  final TimelineController controller;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  ComposerMode _shownMode = const Composing();

  TimelineController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onMode);
    _text.addListener(() => setState(() {}));
    _focus.onKeyEvent = _onKey;
  }

  @override
  void dispose() {
    c.removeListener(_onMode);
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
      _text.text = mode.message.text;
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
    } else if (wasEditing && mode is Composing) {
      _text.clear();
    }
    if (mode is! Composing) _focus.requestFocus();
    setState(() {});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape && c.mode is! Composing) {
      c.cancelMode();
      return KeyEventResult.handled;
    }
    final enter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (enter && !HardwareKeyboard.instance.isShiftPressed) {
      _send();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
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
    return Material(
      color: scheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (mode is! Composing)
                _ModeBanner(mode: mode, onCancel: c.cancelMode),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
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
                    tooltip: mode is Editing ? 'Save' : 'Send',
                    onPressed: canSend ? _send : null,
                    icon: Icon(
                      mode is Editing ? Icons.check : Icons.send_rounded,
                    ),
                  ),
                ],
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
