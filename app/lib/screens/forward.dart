import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/timeline.dart';
import '../state/files.dart';
import '../state/share.dart';
import '../state/timeline_controller.dart';
import '../widgets/data_saver.dart';
import 'share_screen.dart';

/// One line for [m] where its content isn't shown (the forward picker).
String describeMessage(ChatMessage m) => switch (m.kind) {
  MessageKind.image => m.caption ?? 'Photo',
  MessageKind.video => m.caption ?? 'Video',
  MessageKind.audio => 'Audio',
  MessageKind.file => 'File: ${m.text}',
  MessageKind.sticker => 'Sticker',
  MessageKind.location => 'Location',
  _ => m.text,
};

/// The text to copy for [messages]: one message as it is; several with the
/// sender's name before each, so the conversation still reads right.
String copyText(List<ChatMessage> messages) {
  if (messages.length == 1) return _text(messages.single);
  return [for (final m in messages) '${m.senderName}: ${_text(m)}'].join('\n');
}

String _text(ChatMessage m) => switch (m.kind) {
  MessageKind.text || MessageKind.emote || MessageKind.notice => m.text,
  _ => describeMessage(m),
};

/// Asks for a chat and sends copies of [messages] there; a snackbar says
/// where they went, with a way to open that chat.
Future<void> forwardMessages(
  BuildContext context, {
  required TimelineController controller,
  required List<ChatMessage> messages,
  required List<ChatListEntry> rooms,
  void Function(String roomId)? onOpenRoom,
}) async {
  if (messages.isEmpty) return;
  final messenger = ScaffoldMessenger.of(context);
  final n = messages.length;
  final room = await Navigator.of(context).push<ChatListEntry>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ShareTargetScreen(
        rooms: [
          for (final r in rooms)
            if (!r.isInvite) r,
        ],
        title: n == 1 ? 'Forward to…' : 'Forward $n messages to…',
        shared: Shared(
          text: n == 1
              ? describeMessage(messages.single)
              : copyText(messages.take(3).toList()),
        ),
      ),
    ),
  );
  if (room == null) return;
  final name = room.name.isEmpty ? 'Unnamed chat' : room.name;
  try {
    final sent = await controller.forward(messages, room.id);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          sent == n
              ? 'Forwarded to $name'
              : 'Forwarded $sent of $n messages to $name',
        ),
        action: onOpenRoom == null
            ? null
            : SnackBarAction(
                label: 'Open',
                onPressed: () => onOpenRoom(room.id),
              ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not forward: $e')));
  }
}

/// Hands [messages] to another app through the system's share sheet: their
/// text, and their files (downloaded first if they aren't here yet).
Future<void> shareMessages(
  BuildContext context,
  List<ChatMessage> messages,
) async {
  final downloads = DownloadsScope.maybeOf(context);
  final messenger = ScaffoldMessenger.of(context);
  final texts = <String>[];
  final media = <ChatMessage>[];
  for (final m in messages) {
    final handle = m.media;
    final isFile = const {
      MessageKind.image,
      MessageKind.video,
      MessageKind.audio,
      MessageKind.file,
    }.contains(m.kind);
    if (isFile && handle != null && downloads != null) {
      media.add(m);
      if (m.caption case final caption?) texts.add(caption);
    } else if (!isFile) {
      texts.add(m.text);
    }
  }
  final files = <OutgoingFile>[];
  try {
    for (final m in media) {
      if (!context.mounted) return;
      if (!await allowDownload(context, downloads!, m)) return;
      files.add((
        path: await downloads.playable(m.media!, m.text),
        type: m.mimetype,
      ));
    }
    if (texts.isEmpty && files.isEmpty) return;
    await ShareOut.send(
      text: texts.isEmpty ? null : texts.join('\n\n'),
      files: files,
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not share: $e')));
  }
}

/// Copies [messages] as text, and says so.
void copyMessages(BuildContext context, List<ChatMessage> messages) {
  Clipboard.setData(ClipboardData(text: copyText(messages)));
  ScaffoldMessenger.of(context)
      .showSnackBar(const SnackBar(content: Text('Copied')));
}
