import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import 'avatar.dart';
import 'time_format.dart';

/// The search field that takes the chat header's place while searching.
class ChatSearchField extends StatelessWidget {
  const ChatSearchField({
    super.key,
    required this.controller,
    required this.focus,
  });

  final TextEditingController controller;
  final FocusNode focus;

  @override
  Widget build(BuildContext context) => TextField(
    key: const ValueKey('chat-message-search'),
    controller: controller,
    focusNode: focus,
    autofocus: true,
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(
      hintText: 'Search this chat',
      border: InputBorder.none,
      filled: false,
      suffixIcon: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => controller.text.isEmpty
            ? const SizedBox.shrink()
            : IconButton(
                tooltip: 'Clear',
                onPressed: () {
                  controller.clear();
                  focus.requestFocus();
                },
                icon: const Icon(Icons.close),
              ),
      ),
    ),
  );
}

/// What a chat search found, over the messages: one row per message, newest
/// first, the query's words in bold.
class ChatSearchResults extends StatelessWidget {
  const ChatSearchResults({
    super.key,
    required this.query,
    required this.hits,
    required this.error,
    required this.onOpen,
  });

  final String query;

  /// `null` while searching.
  final List<SearchHit>? hits;
  final String? error;
  final void Function(SearchHit hit) onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hits = this.hits;
    final note = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Text(
        'Only messages on this device are searched: what it has loaded '
        'and could decrypt.',
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final Widget body;
    if (error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Couldn’t search: $error', textAlign: TextAlign.center),
        ),
      );
    } else if (hits == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (hits.isEmpty) {
      body = ListView(
        children: [
          const SizedBox(height: 48),
          Icon(
            Icons.search_off,
            size: 40,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            'No messages found',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          note,
        ],
      );
    } else {
      final words = query.trim().split(RegExp(r'\s+'));
      body = ListView.builder(
        key: const ValueKey('chat-search-results'),
        itemCount: hits.length + 1,
        itemBuilder: (context, i) {
          if (i == hits.length) return note;
          final hit = hits[i];
          return _HitTile(hit: hit, words: words, onTap: () => onOpen(hit));
        },
      );
    }
    return Material(color: theme.colorScheme.surface, child: body);
  }
}

class _HitTile extends StatelessWidget {
  const _HitTile({required this.hit, required this.words, required this.onTap});

  final SearchHit hit;
  final List<String> words;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final time = DateTime.fromMillisecondsSinceEpoch(hit.timestamp.toInt());
    return InkWell(
      key: ValueKey('search-hit-${hit.key}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InitialsAvatar(name: hit.senderName, seed: hit.senderId, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          hit.senderName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        shortStamp(time),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text.rich(
                    TextSpan(
                      children: highlightWords(
                        hit.snippet,
                        words,
                        TextStyle(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [text] in spans, the parts matching any of [words] (case ignored) in
/// [style].
List<TextSpan> highlightWords(
  String text,
  List<String> words,
  TextStyle style,
) {
  final needles = [
    for (final w in words)
      if (w.isNotEmpty) RegExp.escape(w),
  ];
  if (needles.isEmpty) return [TextSpan(text: text)];
  final pattern = RegExp(needles.join('|'), caseSensitive: false);
  final spans = <TextSpan>[];
  var at = 0;
  for (final m in pattern.allMatches(text)) {
    if (m.start == m.end) continue;
    if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
    spans.add(TextSpan(text: m[0], style: style));
    at = m.end;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return spans;
}
