import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../state/files.dart';
import '../widgets/avatar.dart';
import 'chat_list_screen.dart' show filterChats;

/// Chooses the chat for files shared from another app. Pops with the chat, or
/// null if the user went back.
class ShareTargetScreen extends StatefulWidget {
  const ShareTargetScreen({
    super.key,
    required this.rooms,
    required this.paths,
  });

  /// The chats to choose from, in list order (no invitations).
  final List<ChatListEntry> rooms;
  final List<String> paths;

  @override
  State<ShareTargetScreen> createState() => _ShareTargetScreenState();
}

class _ShareTargetScreenState extends State<ShareTargetScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String get _what {
    final n = widget.paths.length;
    final photos = widget.paths.every(looksLikePhoto);
    return photos
        ? (n == 1 ? 'photo' : '$n photos')
        : (n == 1 ? 'file' : '$n files');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text('Send $_what to…'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: TextField(
              key: const ValueKey('share-search'),
              controller: _search,
              decoration: InputDecoration(
                hintText: 'Search chats',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                filled: true,
                fillColor: scheme.surfaceContainerHigh,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (q) {
                final found = filterChats(widget.rooms, q);
                if (found.isNotEmpty) Navigator.of(context).pop(found.first);
              },
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          _Preview(paths: widget.paths),
          Expanded(
            child: ListenableBuilder(
              listenable: _search,
              builder: (context, _) {
                final shown = filterChats(widget.rooms, _search.text);
                if (shown.isEmpty) {
                  return const Center(child: Text('No chats found'));
                }
                return ListView.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, i) {
                    final room = shown[i];
                    return ListTile(
                      key: ValueKey(room.id),
                      leading: InitialsAvatar(
                        name: room.name,
                        seed: room.id,
                        image: room.avatarUrl,
                      ),
                      title: Text(
                        room.name.isEmpty ? 'Unnamed chat' : room.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(context).pop(room),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// A strip of the shared pictures, so it's clear what is about to be sent.
class _Preview extends StatelessWidget {
  const _Preview({required this.paths});
  final List<String> paths;

  @override
  Widget build(BuildContext context) {
    final photos = paths.where(looksLikePhoto).toList();
    if (photos.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final px = (72 * MediaQuery.devicePixelRatioOf(context)).ceil();
    return SizedBox(
      height: 88,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        itemCount: photos.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, i) => ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.file(
            File(photos[i]),
            width: 72,
            height: 72,
            cacheWidth: px,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Container(
              width: 72,
              color: scheme.surfaceContainerHighest,
              child: const Icon(Icons.broken_image_outlined),
            ),
          ),
        ),
      ),
    );
  }
}
