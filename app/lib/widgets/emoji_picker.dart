import 'package:material_ui/material_ui.dart';

import '../src/rust/api/emoji.dart';
import '../src/rust/api/timeline.dart';
import 'emoji_data.dart';
import 'mxc_image.dart';

enum PickerTab { emoji, custom, stickers }

/// Standard emoji, the user's custom emoji and stickers, with search.
class EmojiPicker extends StatefulWidget {
  const EmojiPicker({
    super.key,
    required this.packs,
    required this.onEmoji,
    required this.onCustomEmoji,
    required this.onSticker,
    this.isEverywhere,
    this.onSetEverywhere,
  });

  final List<ImagePack> packs;

  /// Whether a pack is offered in all chats; defaults to the pack's own flag.
  final bool Function(ImagePack)? isEverywhere;

  /// Lets room packs be offered in all chats; hidden when `null`.
  final void Function(ImagePack, bool enabled)? onSetEverywhere;
  final void Function(String emoji) onEmoji;
  final void Function(PackItem) onCustomEmoji;
  final void Function(PackItem) onSticker;

  @override
  State<EmojiPicker> createState() => _EmojiPickerState();
}

class _EmojiPickerState extends State<EmojiPicker> {
  /// Remembered while the app runs, so sticker users land on stickers.
  static PickerTab lastTab = PickerTab.emoji;

  PickerTab _tab = lastTab;
  String _query = '';

  void _select(PickerTab tab) => setState(() => _tab = lastTab = tab);

  /// Packs with items for [stickers] (or custom emoji) matching the search.
  List<(ImagePack, List<PackItem>)> _packSections({required bool stickers}) {
    final q = _query.trim().toLowerCase();
    final seen = <String>{};
    final out = <(ImagePack, List<PackItem>)>[];
    for (final p in widget.packs) {
      final items = p.items.where((i) {
        if (stickers ? !i.sticker : !i.emoticon) return false;
        // The same image in several packs shows once, under its first pack.
        if (!seen.add('${i.url}|${i.shortcode}')) return false;
        return q.isEmpty ||
            i.shortcode.toLowerCase().contains(q) ||
            i.description.toLowerCase().contains(q);
      }).toList();
      if (items.isNotEmpty) out.add((p, items));
    }
    return out;
  }

  List<(String, List<UnicodeEmoji>)> get _emojiSections {
    final q = _query.trim().toLowerCase();
    final byCategory = <EmojiCategory, List<UnicodeEmoji>>{};
    for (final e in StandardEmoji.all) {
      final matches =
          q.isEmpty ||
          e.name.contains(q) ||
          e.shortcodes.any((c) => c.contains(q));
      if (!matches) continue;
      byCategory.putIfAbsent(e.category, () => []).add(e);
    }
    return [
      for (final MapEntry(key: c, value: list) in byCategory.entries)
        (StandardEmoji.categoryNames[c] ?? '', list),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sliver = switch (_tab) {
      PickerTab.emoji => _emojiSlivers(context),
      PickerTab.custom => _packSlivers(context, stickers: false),
      PickerTab.stickers => _packSlivers(context, stickers: true),
    };
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SizedBox(
        height: 340,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: SegmentedButton<PickerTab>(
                segments: const [
                  ButtonSegment(value: PickerTab.emoji, label: Text('Emoji')),
                  ButtonSegment(value: PickerTab.custom, label: Text('Custom')),
                  ButtonSegment(
                    value: PickerTab.stickers,
                    label: Text('Stickers'),
                  ),
                ],
                selected: {_tab},
                showSelectedIcon: false,
                onSelectionChanged: (v) => _select(v.first),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search',
                  prefixIcon: Icon(Icons.search, size: 20),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 10),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: sliver.isEmpty
                  ? _Empty(tab: _tab, searching: _query.trim().isNotEmpty)
                  : CustomScrollView(slivers: sliver),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, String title, {ImagePack? pack}) {
    final theme = Theme.of(context);
    final toggle = widget.onSetEverywhere;
    Widget? action;
    if (pack != null && pack.roomId != null && toggle != null) {
      final on = widget.isEverywhere?.call(pack) ?? pack.everywhere;
      action = TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => toggle(pack, !on),
        icon: Icon(
          on ? Icons.check_circle : Icons.add_circle_outline,
          size: 18,
        ),
        label: Text(on ? 'In all chats' : 'Use in all chats'),
      );
    }
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        12,
        action == null ? 10 : 2,
        4,
        action == null ? 4 : 0,
      ),
      sliver: SliverToBoxAdapter(
        child: Row(
          children: [
            Expanded(child: Text(title, style: theme.textTheme.labelLarge)),
            ?action,
          ],
        ),
      ),
    );
  }

  List<Widget> _emojiSlivers(BuildContext context) => [
    for (final (title, list) in _emojiSections) ...[
      _header(context, title),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 44,
          ),
          itemCount: list.length,
          itemBuilder: (context, i) {
            final e = list[i];
            return Tooltip(
              message: e.shortcodes.isEmpty
                  ? e.name
                  : ':${e.shortcodes.first}:',
              waitDuration: const Duration(milliseconds: 600),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => widget.onEmoji(e.emoji),
                child: Center(
                  child: Text(e.emoji, style: const TextStyle(fontSize: 26)),
                ),
              ),
            );
          },
        ),
      ),
    ],
  ];

  List<Widget> _packSlivers(BuildContext context, {required bool stickers}) {
    final cell = stickers ? 104.0 : 48.0;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return [
      for (final (pack, items) in _packSections(stickers: stickers)) ...[
        _header(context, pack.name, pack: pack),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: cell,
            ),
            itemCount: items.length,
            itemBuilder: (context, i) {
              final item = items[i];
              return Tooltip(
                message: ':${item.shortcode}:',
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => stickers
                      ? widget.onSticker(item)
                      : widget.onCustomEmoji(item),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: MxcImage(
                      handle: item.url,
                      maxSize: (cell * dpr).ceil(),
                      animated: true,
                      fit: BoxFit.contain,
                      semanticLabel: item.shortcode,
                      placeholder: Center(
                        child: Text(
                          item.shortcode,
                          maxLines: 1,
                          style: const TextStyle(fontSize: 9),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ];
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.tab, required this.searching});
  final PickerTab tab;
  final bool searching;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = searching
        ? 'Nothing matches your search.'
        : switch (tab) {
            PickerTab.stickers => 'No stickers yet. Sticker packs from this chat, its spaces, and packs you enabled everywhere show up here.',
            PickerTab.custom => 'No custom emoji yet. Emoji packs from this chat, its spaces, and packs you enabled everywhere show up here.',
            PickerTab.emoji => 'No emoji.',
          };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
